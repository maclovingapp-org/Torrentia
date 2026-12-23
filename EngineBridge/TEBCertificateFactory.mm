#import "TEBSession.h"
#import "Internal/TEBConversions.hpp"

#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>
#include <openssl/rand.h>
#include <openssl/err.h>
#include <arpa/inet.h>
#include <memory>

namespace {

template <typename T, void (*Free)(T *)>
struct Deleter { void operator()(T *p) const { if (p) Free(p); } };

using PKeyPtr = std::unique_ptr<EVP_PKEY, Deleter<EVP_PKEY, EVP_PKEY_free>>;
using X509Ptr = std::unique_ptr<X509, Deleter<X509, X509_free>>;
using PKCS12Ptr = std::unique_ptr<PKCS12, Deleter<PKCS12, PKCS12_free>>;
using NamesPtr = std::unique_ptr<GENERAL_NAMES, Deleter<GENERAL_NAMES, GENERAL_NAMES_free>>;

NSString *lastOpenSSLError() {
    unsigned long code = ERR_get_error();
    if (code == 0) return @"OpenSSL error";
    char buffer[256];
    ERR_error_string_n(code, buffer, sizeof buffer);
    return [NSString stringWithUTF8String:buffer] ?: @"OpenSSL error";
}

bool addExtension(X509 *cert, int nid, char const *value) {
    X509V3_CTX ctx;
    X509V3_set_ctx_nodb(&ctx);
    X509V3_set_ctx(&ctx, cert, cert, nullptr, nullptr, 0);
    X509_EXTENSION *ext = X509V3_EXT_conf_nid(nullptr, &ctx, nid, value);
    if (!ext) return false;
    bool ok = X509_add_ext(cert, ext, -1) == 1;
    X509_EXTENSION_free(ext);
    return ok;
}

} // namespace

@implementation TEBCertificateFactory

+ (NSData *)selfSignedPKCS12WithCommonName:(NSString *)commonName
                                  dnsNames:(NSArray<NSString *> *)dnsNames
                               ipAddresses:(NSArray<NSString *> *)ipAddresses
                                 validDays:(int)validDays
                                  password:(NSString *)password
                         sha256Fingerprint:(NSString **)fingerprint
                                     error:(NSError **)error {
    ERR_clear_error();
    PKeyPtr key(EVP_EC_gen("P-256"));
    X509Ptr cert(X509_new());
    if (!key || !cert) {
        if (error) *error = teb::makeError(TEBErrorCodeGeneric, lastOpenSSLError());
        return nil;
    }
    X509_set_version(cert.get(), 2);
    unsigned char serial[16];
    RAND_bytes(serial, sizeof serial);
    serial[0] &= 0x7F;
    BIGNUM *bn = BN_bin2bn(serial, sizeof serial, nullptr);
    BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(cert.get()));
    BN_free(bn);
    X509_gmtime_adj(X509_getm_notBefore(cert.get()), -60 * 60);
    X509_gmtime_adj(X509_getm_notAfter(cert.get()), static_cast<long>(std::max(1, validDays)) * 24 * 60 * 60);
    X509_set_pubkey(cert.get(), key.get());

    X509_NAME *name = X509_get_subject_name(cert.get());
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_UTF8, reinterpret_cast<unsigned char const *>(commonName.UTF8String), -1, -1, 0);
    X509_NAME_add_entry_by_txt(name, "O", MBSTRING_UTF8, reinterpret_cast<unsigned char const *>("Torrentia Remote Access (self-signed)"), -1, -1, 0);
    X509_set_issuer_name(cert.get(), name);

    NSMutableArray<NSString *> *san = [NSMutableArray array];
    for (NSString *dns in dnsNames) if (dns.length) [san addObject:[@"DNS:" stringByAppendingString:dns]];
    for (NSString *ip in ipAddresses) if (ip.length) [san addObject:[@"IP:" stringByAppendingString:ip]];
    bool ok = addExtension(cert.get(), NID_basic_constraints, "critical,CA:FALSE")
        && addExtension(cert.get(), NID_key_usage, "critical,digitalSignature")
        && addExtension(cert.get(), NID_ext_key_usage, "serverAuth")
        && addExtension(cert.get(), NID_subject_key_identifier, "hash");
    if (ok && san.count > 0) {
        ok = addExtension(cert.get(), NID_subject_alt_name, [san componentsJoinedByString:@","].UTF8String);
    }
    if (!ok || X509_sign(cert.get(), key.get(), EVP_sha256()) == 0) {
        if (error) *error = teb::makeError(TEBErrorCodeGeneric, lastOpenSSLError());
        return nil;
    }

    // 3DES/SHA-1 PBE keeps the PKCS#12 importable by every supported macOS Security.framework.
    PKCS12Ptr p12(PKCS12_create(password.UTF8String, "Torrentia Remote Access", key.get(), cert.get(), nullptr,
                                NID_pbe_WithSHA1And3_Key_TripleDES_CBC, NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                                PKCS12_DEFAULT_ITER, 1, 0));
    if (!p12) {
        if (error) *error = teb::makeError(TEBErrorCodeGeneric, lastOpenSSLError());
        return nil;
    }
    int length = i2d_PKCS12(p12.get(), nullptr);
    if (length <= 0) {
        if (error) *error = teb::makeError(TEBErrorCodeGeneric, lastOpenSSLError());
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:static_cast<NSUInteger>(length)];
    unsigned char *out = static_cast<unsigned char *>(data.mutableBytes);
    i2d_PKCS12(p12.get(), &out);

    if (fingerprint) {
        unsigned char md[EVP_MAX_MD_SIZE];
        unsigned int mdLength = 0;
        X509_digest(cert.get(), EVP_sha256(), md, &mdLength);
        NSMutableString *hex = [NSMutableString string];
        for (unsigned int i = 0; i < mdLength; ++i) [hex appendFormat:@"%s%02X", i ? ":" : "", md[i]];
        *fingerprint = hex;
    }
    return data;
}

@end
