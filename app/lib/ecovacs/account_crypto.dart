import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5, sha1;
import 'package:pointycastle/export.dart';
import 'package:pointycastle/asn1.dart';

String md5Hex(String text) => md5.convert(utf8.encode(text)).toString();

/// Firma del pedido de video. El prefijo es una constante de la app oficial,
/// publicada en home-assistant-ecovacs-live (MIT); no identifica a la cuenta.
String watchSignature(String timestamp) => sha1
    .convert(utf8.encode('ecovacs2ea31cf06e6711eaa0aff7b9558a534e$timestamp'))
    .toString();

/// Firma que Ecovacs exige en los pedidos de login.
Map<String, String> signParams(
  Map<String, String> params,
  Map<String, String> extraSigned,
  String key,
  String secret,
) {
  final all = {...extraSigned, ...params};
  final names = all.keys.toList()..sort();
  final text = '$key${names.map((n) => '$n=${all[n]}').join()}$secret';
  return {...params, 'authSign': md5Hex(text), 'authAppkey': key};
}

SecureRandom _random() {
  final source = Random.secure();
  final seed = Uint8List.fromList(
    List.generate(32, (_) => source.nextInt(256)),
  );
  return FortunaRandom()..seed(KeyParameter(seed));
}

const _rsaOid = '1.2.840.113549.1.1.1';
const _ecOid = '1.2.840.10045.2.1';

/// Cifra email y contraseña para el login, con la clave pública (DER) que
/// publica Ecovacs: RSA PKCS#1 v1.5 o ECIES sobre P-256.
String encryptText(String text, Uint8List publicKeyDer) {
  final spki = ASN1Parser(publicKeyDer).nextObject() as ASN1Sequence;
  final algorithm = spki.elements![0] as ASN1Sequence;
  final oid =
      (algorithm.elements![0] as ASN1ObjectIdentifier).objectIdentifierAsString;
  final bits = spki.elements![1] as ASN1BitString;
  final key = Uint8List.fromList(bits.stringValues!);
  final data = Uint8List.fromList(utf8.encode(text));
  return base64.encode(switch (oid) {
    _rsaOid => _rsaEncrypt(key, data),
    _ecOid => eciesEncrypt(key, data),
    _ => throw FormatException('Clave pública de tipo $oid no soportada'),
  });
}

Uint8List _rsaEncrypt(Uint8List key, Uint8List data) {
  final seq = ASN1Parser(key).nextObject() as ASN1Sequence;
  final modulus = (seq.elements![0] as ASN1Integer).integer!;
  final exponent = (seq.elements![1] as ASN1Integer).integer!;
  final cipher = PKCS1Encoding(RSAEngine())
    ..init(
      true,
      ParametersWithRandom(
        PublicKeyParameter<RSAPublicKey>(RSAPublicKey(modulus, exponent)),
        _random(),
      ),
    );
  return cipher.process(data);
}

/// Salida: clave efímera sin comprimir || nonce (12) || cifrado || tag (16).
Uint8List eciesEncrypt(Uint8List publicPoint, Uint8List data) {
  final random = _random();
  final domain = ECCurve_secp256r1();
  final peer = ECPublicKey(domain.curve.decodePoint(publicPoint), domain);
  final pair =
      (ECKeyGenerator()..init(
            ParametersWithRandom(ECKeyGeneratorParameters(domain), random),
          ))
          .generateKeyPair();
  final ephemeral = pair.publicKey.Q!.getEncoded(false);
  final shared = (ECDHBasicAgreement()..init(pair.privateKey))
      .calculateAgreement(peer);
  final nonce = random.nextBytes(12);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(
        KeyParameter(eciesKey(shared, ephemeral)),
        128,
        nonce,
        Uint8List(0),
      ),
    );
  return Uint8List.fromList([...ephemeral, ...nonce, ...cipher.process(data)]);
}

Uint8List eciesKey(BigInt shared, Uint8List ephemeral) {
  final hex = shared.toRadixString(16).padLeft(64, '0');
  final secret = Uint8List.fromList([
    for (var i = 0; i < 64; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
  final hkdf = HKDFKeyDerivator(SHA256Digest())
    ..init(HkdfParameters(secret, 32, null, ephemeral));
  final key = Uint8List(32);
  hkdf.deriveKey(null, 0, key, 0);
  return key;
}
