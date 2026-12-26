//! 对称加密 JS 对象桥（对齐 Android `JsEncodeUtils.createSymmetricCrypto`）
//!
//! 原版返回 hutool `SymmetricCrypto` 实例，书源以链式调用：
//! ```js
//! const cipher = java.createSymmetricCrypto("AES/CBC/NoPadding", key, iv);
//! return cipher.decrypt(result); // Uint8Array → Uint8Array（漫画 imageDecode）
//! java.aesBase64DecodeToString(b64, key, "AES/CBC/PKCS5Padding", iv);
//! ```
//!
//! 重构版此前 `createSymmetricCrypto` 只返回 `"AES/CBC"` 字符串，
//! `.decrypt` 恒失败 → 密文原样进 Image.memory → Invalid image data。
//! — Reasonix + Rust

use std::cell::RefCell;
use std::rc::Rc;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use rquickjs::function::Opt;
use rquickjs::{Ctx, Function, Object, Result as JsResult, TypedArray, Value};

use legado_core::crypto::{self, parse_transformation};

fn js_err(msg: impl Into<String>) -> rquickjs::Error {
    rquickjs::Error::FromJs {
        from: "String",
        to: "SymmetricCrypto",
        message: Some(msg.into()),
    }
}

/// 宽松 Base64 解码（去空白、补齐 padding）
fn b64_decode_lenient(s: &str) -> Result<Vec<u8>, String> {
    let cleaned: String = s.chars().filter(|c| !c.is_whitespace()).collect();
    if cleaned.is_empty() {
        return Err("Empty Base64 data".to_string());
    }
    let pad = (4 - cleaned.len() % 4) % 4;
    let padded = format!("{}{}", cleaned, "=".repeat(pad));
    B64.decode(&padded)
        .map_err(|e| format!("Invalid Base64 data: {e}"))
}

/// JS 值 → 密钥/IV 字节：String 按 UTF-8；Uint8Array 取原始字节
fn value_to_key_bytes<'js>(v: &Value<'js>) -> JsResult<Vec<u8>> {
    if let Some(s) = v.as_string() {
        return Ok(s.to_string()?.into_bytes());
    }
    if let Ok(arr) = TypedArray::<u8>::from_value(v.clone()) {
        if let Some(bytes) = unsafe { arr.as_bytes() } {
            return Ok(bytes.to_vec());
        }
    }
    Err(js_err(
        "key/iv must be String or Uint8Array (对齐 Android ByteArray/String 重载)",
    ))
}

/// JS 密文 → 字节：Uint8Array 原样；String 按 Base64 解码（对齐 hutool decrypt(String)）
fn value_to_cipher_bytes<'js>(v: &Value<'js>) -> JsResult<Vec<u8>> {
    if let Ok(arr) = TypedArray::<u8>::from_value(v.clone()) {
        if let Some(bytes) = unsafe { arr.as_bytes() } {
            return Ok(bytes.to_vec());
        }
    }
    if let Some(s) = v.as_string() {
        return b64_decode_lenient(&s.to_string()?).map_err(js_err);
    }
    Err(js_err("decrypt input must be String(Base64) or Uint8Array"))
}

/// JS 明文 → 字节：String UTF-8；Uint8Array 原样
fn value_to_plain_bytes<'js>(v: &Value<'js>) -> JsResult<Vec<u8>> {
    if let Some(s) = v.as_string() {
        return Ok(s.to_string()?.into_bytes());
    }
    if let Ok(arr) = TypedArray::<u8>::from_value(v.clone()) {
        if let Some(bytes) = unsafe { arr.as_bytes() } {
            return Ok(bytes.to_vec());
        }
    }
    Err(js_err("encrypt input must be String or Uint8Array"))
}

/// 对称加密状态（对齐 hutool SymmetricCrypto 持有 key/iv/transformation）
struct SymState {
    transformation: String,
    key: Vec<u8>,
    iv: Option<Vec<u8>>,
}

impl SymState {
    fn decrypt(&self, data: &[u8]) -> Result<Vec<u8>, String> {
        crypto::symmetric_decrypt(&self.transformation, &self.key, self.iv.as_deref(), data)
            .map_err(|e| e.to_string())
    }

    fn encrypt(&self, data: &[u8]) -> Result<Vec<u8>, String> {
        crypto::symmetric_encrypt(&self.transformation, &self.key, self.iv.as_deref(), data)
            .map_err(|e| e.to_string())
    }
}

/// 构建 createSymmetricCrypto 返回对象
///
/// 方法对齐 hutool：`decrypt` / `decryptStr` / `encrypt` / `encryptBase64` / `encryptHex` / `setIv`
pub fn build_symmetric_crypto_object<'js>(
    ctx: Ctx<'js>,
    transformation: &str,
    key: &[u8],
    iv: Option<&[u8]>,
) -> JsResult<Object<'js>> {
    // 预先校验 transformation，失败尽早报错（避免书源侧 cipher.decrypt 才炸）
    let (algo, mode, _padding) = parse_transformation(transformation).map_err(js_err)?;
    match algo.as_str() {
        "AES" if mode == "CBC" || mode == "ECB" || mode == "NONE" => {}
        "DES" | "RC4" => {}
        // 3DES（#135 阅文 QDSign 解密：DESede/CBC/PKCS5Padding 16 字节密钥）
        "DESEDE" if mode == "CBC" || mode == "ECB" => {}
        _ => {
            return Err(js_err(format!(
                "Unsupported algorithm: {algo} (supported: AES/DES/DESEDE/RC4)"
            )));
        }
    }

    let state = Rc::new(RefCell::new(SymState {
        transformation: transformation.to_string(),
        key: key.to_vec(),
        iv: iv.map(|v| v.to_vec()),
    }));

    let obj = Object::new(ctx.clone())?;

    // decrypt(data) -> Uint8Array（对齐 hutool decrypt → byte[]）
    {
        let st = Rc::clone(&state);
        let f = Function::new(
            ctx.clone(),
            move |ctx: Ctx<'js>, data: Value<'js>| -> JsResult<TypedArray<'js, u8>> {
                let bytes = value_to_cipher_bytes(&data)?;
                let pt = st.borrow().decrypt(&bytes).map_err(js_err)?;
                TypedArray::new(ctx, pt)
            },
        )?;
        obj.set("decrypt", f)?;
    }

    // decryptStr(data) -> String
    {
        let st = Rc::clone(&state);
        let f = Function::new(ctx.clone(), move |data: Value<'js>| -> JsResult<String> {
            let bytes = value_to_cipher_bytes(&data)?;
            let pt = st.borrow().decrypt(&bytes).map_err(js_err)?;
            String::from_utf8(pt).map_err(|e| js_err(format!("UTF-8 decode: {e}")))
        })?;
        obj.set("decryptStr", f)?;
    }

    // encrypt(data) -> Uint8Array
    {
        let st = Rc::clone(&state);
        let f = Function::new(
            ctx.clone(),
            move |ctx: Ctx<'js>, data: Value<'js>| -> JsResult<TypedArray<'js, u8>> {
                let bytes = value_to_plain_bytes(&data)?;
                let ct = st.borrow().encrypt(&bytes).map_err(js_err)?;
                TypedArray::new(ctx, ct)
            },
        )?;
        obj.set("encrypt", f)?;
    }

    // encryptBase64(data) -> String
    {
        let st = Rc::clone(&state);
        let f = Function::new(ctx.clone(), move |data: Value<'js>| -> JsResult<String> {
            let bytes = value_to_plain_bytes(&data)?;
            let ct = st.borrow().encrypt(&bytes).map_err(js_err)?;
            Ok(B64.encode(ct))
        })?;
        obj.set("encryptBase64", f)?;
    }

    // encryptHex(data) -> String
    {
        let st = Rc::clone(&state);
        let f = Function::new(ctx.clone(), move |data: Value<'js>| -> JsResult<String> {
            let bytes = value_to_plain_bytes(&data)?;
            let ct = st.borrow().encrypt(&bytes).map_err(js_err)?;
            Ok(hex::encode(ct))
        })?;
        obj.set("encryptHex", f)?;
    }

    // 注意：不实现 setIv 链式返回 this——在 rquickjs 中闭包捕获 Object 自引用
    // 会导致 Runtime drop 时 gc_obj_list 非空断言崩溃。IV 请在
    // createSymmetricCrypto(transformation, key, iv) 第三参传入（对齐 51 漫画等用法）。

    Ok(obj)
}

/// 从可选 JS 参数解析 key/iv（String | Uint8Array）
pub fn parse_key_iv_args<'js>(
    key: Value<'js>,
    iv: Opt<Value<'js>>,
) -> JsResult<(Vec<u8>, Option<Vec<u8>>)> {
    let key_bytes = value_to_key_bytes(&key)?;
    let iv_bytes = match iv.0 {
        Some(v) if !v.is_null() && !v.is_undefined() => Some(value_to_key_bytes(&v)?),
        _ => None,
    };
    Ok((key_bytes, iv_bytes))
}

/// aesBase64DecodeToString(str, key, transformation, iv) — 对齐 JsEncodeUtils 同名方法
pub fn aes_base64_decode_to_string(
    ciphertext_b64: &str,
    key: &str,
    transformation: &str,
    iv: &str,
) -> Result<String, String> {
    let data = b64_decode_lenient(ciphertext_b64)?;
    let pt = crypto::symmetric_decrypt(transformation, key.as_bytes(), Some(iv.as_bytes()), &data)
        .map_err(|e| e.to_string())?;
    String::from_utf8(pt).map_err(|e| format!("UTF-8 decode: {e}"))
}

// ---------------------------------------------------------------------------
// 已弃用对称加密族（原版 JsEncodeUtils「对称加密解密old」段）共享实现
// （批6b：G-05/SUG-05 补齐 15 个 deprecated 别称的底层支撑）
// ---------------------------------------------------------------------------

/// 是否纯十六进制字符（空串为 true——对齐 Kotlin `String.isHex()` 的
/// `all{}` 空集真语义，StringExtensions.kt:83-87）
fn is_hex_text(s: &str) -> bool {
    s.chars().all(|c| c.is_ascii_hexdigit())
}

/// 原版密文入参解码：纯 hex → hex 解码；否则 → 宽松 Base64
///
/// 对齐原版 `SymmetricCryptoAndroid.decrypt(String)`（SymmetricCryptoAndroid.kt:38-45）：
/// `if (data.isHex()) HexUtil.decodeHex(data) else Base64.decode(data)`。
/// deprecated 族的 decrypt/decryptStr 都经此入口——hutool `decryptStr(String)`
/// 内部调用 `decrypt(String)`，虚分发命中 Android 覆写。
///
/// 注意原版怪癖照录：全为 hex 字符的 Base64 串（如 `"abcdef"`）会被判 hex
/// 而误解码——原版同款行为，不为「修」它而偏离语料已依赖的行为。
/// 与本模块既有 `aes_base64_decode_to_string`（仅 Base64）的差异即在此 hex 分支。
pub fn decode_ciphertext_arg(s: &str) -> Result<Vec<u8>, String> {
    if is_hex_text(s) {
        hex::decode(s).map_err(|e| format!("Hex decode: {e}"))
    } else {
        b64_decode_lenient(s)
    }
}

/// ArgsBase64 族 key/iv 入参的 Base64 解码（宽松：去空白、补齐 padding）
///
/// 原版用 `android.util.Base64.decode(x, Base64.NO_WRAP)`（非法输入抛异常）；
/// 此处复用本模块既有宽松解码——偏差方向「比原版更宽容」（原版拒绝的输入
/// 这里可能接受），不会把原版可用的书源变失败。
pub fn decode_base64_arg(s: &str) -> Result<Vec<u8>, String> {
    b64_decode_lenient(s)
}

/// legacy 族共享：解密（hex/Base64 密文入参）→ 明文字符串（UTF-8 严格）
pub fn legacy_decrypt_to_string(
    transformation: &str,
    key: &[u8],
    iv: Option<&[u8]>,
    cipher_arg: &str,
) -> Result<String, String> {
    let data = decode_ciphertext_arg(cipher_arg)?;
    let pt =
        crypto::symmetric_decrypt(transformation, key, iv, &data).map_err(|e| e.to_string())?;
    String::from_utf8(pt).map_err(|e| format!("UTF-8 decode: {e}"))
}

/// legacy 族共享：解密（hex/Base64 密文入参）→ 明文字节
pub fn legacy_decrypt_to_bytes(
    transformation: &str,
    key: &[u8],
    iv: Option<&[u8]>,
    cipher_arg: &str,
) -> Result<Vec<u8>, String> {
    let data = decode_ciphertext_arg(cipher_arg)?;
    crypto::symmetric_decrypt(transformation, key, iv, &data).map_err(|e| e.to_string())
}

/// legacy 族共享：加密 → Base64 串（标准 alphabet 带 padding 无换行——对齐
/// 本模块既有 `encryptBase64` 与原版 `SymmetricCryptoAndroid.encryptBase64`
/// → `EncoderUtils.base64Encode` 口径）
pub fn legacy_encrypt_to_base64(
    transformation: &str,
    key: &[u8],
    iv: Option<&[u8]>,
    plain: &str,
) -> Result<String, String> {
    let ct = crypto::symmetric_encrypt(transformation, key, iv, plain.as_bytes())
        .map_err(|e| e.to_string())?;
    Ok(B64.encode(ct))
}

/// legacy 族共享：加密 → 密文字节
pub fn legacy_encrypt_to_bytes(
    transformation: &str,
    key: &[u8],
    iv: Option<&[u8]>,
    plain: &str,
) -> Result<Vec<u8>, String> {
    crypto::symmetric_encrypt(transformation, key, iv, plain.as_bytes()).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use legado_core::crypto::AesCrypto;

    #[test]
    fn test_aes_base64_decode_to_string_pkcs() {
        let key = "0123456789abcdef";
        let iv = "fedcba9876543210";
        let plain = "kaimanhua-aes-payload";
        let ct = AesCrypto::encrypt_cbc(key.as_bytes(), iv.as_bytes(), plain.as_bytes()).unwrap();
        let b64 = B64.encode(&ct);
        let out = aes_base64_decode_to_string(&b64, key, "AES/CBC/PKCS5Padding", iv).unwrap();
        assert_eq!(out, plain);
    }

    #[test]
    fn test_sym_state_nopadding_bytes() {
        let key = b"0123456789abcdef";
        let iv = b"fedcba9876543210";
        let plain = b"0123456789abcdef0123456789abcdef";
        let ct = AesCrypto::encrypt_cbc_nopadding(key, iv, plain).unwrap();
        let st = SymState {
            transformation: "AES/CBC/NoPadding".into(),
            key: key.to_vec(),
            iv: Some(iv.to_vec()),
        };
        let pt = st.decrypt(&ct).unwrap();
        assert_eq!(&pt, plain);
    }

    // #135 阅文 QDSign：createSymmetricCrypto("DESede/CBC/PKCS5Padding", key0, iv)
    // 16 字节密钥（base64(md5)）→ 双密钥 EDE；此处用 NoPadding 变体验证 SymState
    // 经 symmetric_decrypt 的 DESEDE 分发
    #[test]
    fn test_sym_state_desede_bytes() {
        use legado_core::crypto::TripleDesCrypto;

        let key = b"0123456789abcdef"; // 16 bytes
        let iv = b"00000000";
        let plain = b"DESedeNoPadding1"; // 16 bytes（8 的倍数）
        let ct = TripleDesCrypto::encrypt_cbc_nopadding(key, iv, plain).unwrap();
        let st = SymState {
            transformation: "DESede/CBC/NoPadding".into(),
            key: key.to_vec(),
            iv: Some(iv.to_vec()),
        };
        let pt = st.decrypt(&ct).unwrap();
        assert_eq!(&pt, plain);
    }

    // ── 批6b：deprecated 对称加密族共享助手（字节级）──

    #[test]
    fn test_decode_ciphertext_arg_hex_branch() {
        // 纯 hex 字符 → hex 解码（原版 isHex 分支）
        assert_eq!(decode_ciphertext_arg("0aff").unwrap(), vec![0x0a, 0xff]);
        // 全 hex 字符的 Base64 串：对齐原版误判（isHex 优先于 Base64）
        assert_eq!(
            decode_ciphertext_arg("abcdef").unwrap(),
            vec![0xab, 0xcd, 0xef]
        );
        // 奇数长度 hex → Err（hex::decode 拒绝）
        assert!(decode_ciphertext_arg("abc").is_err());
    }

    #[test]
    fn test_decode_ciphertext_arg_base64_branch() {
        // 含非 hex 字符 → 宽松 Base64
        assert_eq!(
            decode_ciphertext_arg("aGVsbG8=").unwrap(),
            b"hello".to_vec()
        );
        // 无 padding 短串：补齐后可解
        assert_eq!(decode_ciphertext_arg("aGVsbG8").unwrap(), b"hello".to_vec());
        // 含空白：先去空白再解（b64_decode_lenient 口径）
        assert_eq!(
            decode_ciphertext_arg("aGVs bG8=").unwrap(),
            b"hello".to_vec()
        );
        // 非法 Base64 → Err
        assert!(decode_ciphertext_arg("!!!!").is_err());
    }

    #[test]
    fn test_legacy_aes_cbc_roundtrip_bytes_and_base64() {
        let key = b"0123456789abcdef";
        let iv = b"fedcba9876543210";
        let plain = "legacy-family-payload";
        let t = "AES/CBC/PKCS5Padding";
        // 加密 → Base64 → 解密串 往返
        let b64 = legacy_encrypt_to_base64(t, key, Some(iv), plain).unwrap();
        assert_eq!(
            legacy_decrypt_to_string(t, key, Some(iv), &b64).unwrap(),
            plain
        );
        // 加密 → 字节 → hex 密文入参 解密字节 往返（isHex 分支）
        let ct = legacy_encrypt_to_bytes(t, key, Some(iv), plain).unwrap();
        let ct_hex = hex::encode(&ct);
        assert_eq!(
            legacy_decrypt_to_bytes(t, key, Some(iv), &ct_hex).unwrap(),
            plain.as_bytes()
        );
        // 字节级：Base64 入参解密 == hex 入参解密 == 原始明文字节
        assert_eq!(
            legacy_decrypt_to_bytes(t, key, Some(iv), &b64).unwrap(),
            plain.as_bytes()
        );
    }

    #[test]
    fn test_legacy_aes_ecb_roundtrip() {
        let key = b"0123456789abcdef";
        let plain = "ecb-legacy-payload!!"; // 19 字节 → PKCS5 填充
        let t = "AES/ECB/PKCS5Padding";
        // ECB 入参 iv 被忽略（原版 hutool 同款）：传任意 iv 不报错
        let b64 =
            legacy_encrypt_to_base64(t, key, Some(b"ignored----------------"), plain).unwrap();
        assert_eq!(legacy_decrypt_to_string(t, key, None, &b64).unwrap(), plain);
    }

    #[test]
    fn test_legacy_des_cbc_roundtrip() {
        let key = b"12345678"; // DES 8 字节密钥
        let iv = b"87654321";
        let plain = "des-legacy";
        let t = "DES/CBC/PKCS5Padding";
        let b64 = legacy_encrypt_to_base64(t, key, Some(iv), plain).unwrap();
        assert_eq!(
            legacy_decrypt_to_string(t, key, Some(iv), &b64).unwrap(),
            plain
        );
    }

    #[test]
    fn test_legacy_desede_cbc_roundtrip() {
        let key = b"0123456789abcdef"; // 3DES 16 字节密钥（双密钥 EDE2）
        let iv = b"fedcba98"; // DESede 块长 8 字节，IV 须为 8 字节（Java 同口径）
        let plain = "desede-legacy-payload";
        let t = "DESede/CBC/PKCS5Padding";
        let b64 = legacy_encrypt_to_base64(t, key, Some(iv), plain).unwrap();
        assert_eq!(
            legacy_decrypt_to_string(t, key, Some(iv), &b64).unwrap(),
            plain
        );
    }

    #[test]
    fn test_legacy_wrong_key_fails() {
        let key = b"0123456789abcdef";
        let wrong = b"abcdef9876543210";
        let iv = b"fedcba9876543210";
        let t = "AES/CBC/PKCS5Padding";
        let b64 = legacy_encrypt_to_base64(t, key, Some(iv), "payload").unwrap();
        assert!(legacy_decrypt_to_string(t, wrong, Some(iv), &b64).is_err());
    }
}
