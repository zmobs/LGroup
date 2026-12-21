/// 测试专用的 RSA 私钥。
///
/// 用 `openssl genrsa 2048` 随机生成的一次性密钥，**不对应任何真实账号**，
/// 只用来验证 RS256 签名、PEM 解析与令牌换取流程。`pkcs8TestKey` 是同一把
/// 私钥的 PKCS#8 形式，两者签出的 JWT 必须一模一样。
library;

/// PKCS#1 形式（GitHub 生成私钥时给的就是这种）。
const String pkcs1TestKey =
    '-----BEGIN RSA PRIVATE KEY-----\n'
    'MIIEoQIBAAKCAQEAv+5QWckNSDI7RHs5/KRnviTpKeTXw7z0cpYvLwQkDWCoFh4R\n'
    'ZrfhRFXEWR4FOUk+IItPAoPssNTtnxo2Svbw18xGtLW+DPanv2+1VkpKkuNpJn4H\n'
    'E8mmMCkCZfZPeBEbuH2zt3o1Vcyrd3Hc9MI+/z3QTzVfM4K2lK+ZGyTb+huVVh3k\n'
    'uBZRZHvebOoBO76u9H5idyW94SG8+RejLauKzccrbF2j2EXUnSJqT531G0k9maAD\n'
    '0En7UR7sViFB+vxQKZUpCL/4qeRP9gfqd+rT9cumvbadJhxw8+VERe4vbAntS82s\n'
    'MySOM97zidHx0hfaN/qdvrIxTmnq9aRc30qemQIDAQABAoH/KHL4xUiyUyNPKY1I\n'
    't2/WPJHT/57BFzZNo49w9IPes7YY2yK4Djb7sGsl9kzLFi9BDTlCnkUW/nakkWl6\n'
    '4y0PfJwWrC/SAm9/TGtvRgluWKszKJRCV0rGoxaTwCZNdKsaLH5pz3H+LRbpJIAj\n'
    '1APGsMc91md1U4pdUdQRoSDB/pIF6UwL067PAGXOnCsLHllWL+ai72blvKYasfwA\n'
    'XMlgSwjrnhvv4QpSxZYXPyRfpySmnSqgjTZoPhrv2RqUt64F1hc5AbG/ToVGzLxv\n'
    'uivUlSSFsPWzjXYmfZZx5Iyx/CAh1Q947Z/+GkFBmdWWRi27+FnbPCJtViJ/mD4y\n'
    's2lFAoGBAPdKFPFNU8drBYnp9ePBLEJTBhh+4tCpDRcEApKfu/51FfC4y7tMux1k\n'
    'gRTzocQ6zRljQmk1KdbI8yU5smy3ZdSw5iCuwhGHsLorZhM3Tr5FmlYG9K6tY6T1\n'
    'JbNsVwOo/9J1oUQvBa/wqzLzimlzKLyDETNupia4ae73LpdX6npDAoGBAMaxCkg8\n'
    '0oDaNM8qRfik/vqxvZaqlCipoFw/OYapYKIccohE8OLzz8yshNZ9rRpZ2kbOKoZ6\n'
    'ciGxzLSUN+zuv+73zmK4mzN/1C2w0GU1l6GWyckHZMkEtwsJQVc2e0ztAzkWjw5e\n'
    'Q58o8o7icj/HTfmG3ZXaJSTSJdLMn2z/ZpvzAoGBALqajn8gKO48lith/wjkhi9u\n'
    'UxU8+o8WYihSAFcAbm4vkGTcLfCikDg31SgoSJO5A3f67OxTD8ViUghvJ3LeWdtL\n'
    'ufxDo3JzACscAKTTgXoXL8Vm7lC5yo155/8i6+55IsJ/vTekfBgt9iI2oOW93qmS\n'
    'BfLXtk1Vr6qBoAjYcLndAoGAVOzfJDk7EHA0GkhLWBfOFIFcM8X9RdQbAtLTV8eV\n'
    '0jSuj6hH/fmQXD9xF+znzFeTgKgmbQxxNA23HYgsz0zNJOsuf+vACqccndrxeBEM\n'
    'GrlEznQmk/U796+hChHzadH0irYlt1J7PNBXvNL1WmVp4rnOhHqVXcOk/xEPI5uW\n'
    '1BkCgYAZc6yqYBf9KJaY7Y7YYRMH5BuII4QsrqRAIMXTyDcYuBPFFDKoYohnKm3O\n'
    'Z9CegDfAWRwGWeMzpxVEMSaE8gHhuZNw3Dos/Qaibp3BFWvmlXtYV6mlx/UHsy5U\n'
    'aKPkZttItJ3Aqbr1fHopRjCE8OFZsqgLC7zRv52vw7AIwRfveA==\n'
    '-----END RSA PRIVATE KEY-----\n';

/// 同一把私钥的 PKCS#8 形式。
const String pkcs8TestKey =
    '-----BEGIN PRIVATE KEY-----\n'
    'MIIEuwIBADANBgkqhkiG9w0BAQEFAASCBKUwggShAgEAAoIBAQC/7lBZyQ1IMjtE\n'
    'ezn8pGe+JOkp5NfDvPRyli8vBCQNYKgWHhFmt+FEVcRZHgU5ST4gi08Cg+yw1O2f\n'
    'GjZK9vDXzEa0tb4M9qe/b7VWSkqS42kmfgcTyaYwKQJl9k94ERu4fbO3ejVVzKt3\n'
    'cdz0wj7/PdBPNV8zgraUr5kbJNv6G5VWHeS4FlFke95s6gE7vq70fmJ3Jb3hIbz5\n'
    'F6Mtq4rNxytsXaPYRdSdImpPnfUbST2ZoAPQSftRHuxWIUH6/FAplSkIv/ip5E/2\n'
    'B+p36tP1y6a9tp0mHHDz5URF7i9sCe1LzawzJI4z3vOJ0fHSF9o3+p2+sjFOaer1\n'
    'pFzfSp6ZAgMBAAECgf8ocvjFSLJTI08pjUi3b9Y8kdP/nsEXNk2jj3D0g96zthjb\n'
    'IrgONvuwayX2TMsWL0ENOUKeRRb+dqSRaXrjLQ98nBasL9ICb39Ma29GCW5YqzMo\n'
    'lEJXSsajFpPAJk10qxosfmnPcf4tFukkgCPUA8awxz3WZ3VTil1R1BGhIMH+kgXp\n'
    'TAvTrs8AZc6cKwseWVYv5qLvZuW8phqx/ABcyWBLCOueG+/hClLFlhc/JF+nJKad\n'
    'KqCNNmg+Gu/ZGpS3rgXWFzkBsb9OhUbMvG+6K9SVJIWw9bONdiZ9lnHkjLH8ICHV\n'
    'D3jtn/4aQUGZ1ZZGLbv4Wds8Im1WIn+YPjKzaUUCgYEA90oU8U1Tx2sFien148Es\n'
    'QlMGGH7i0KkNFwQCkp+7/nUV8LjLu0y7HWSBFPOhxDrNGWNCaTUp1sjzJTmybLdl\n'
    '1LDmIK7CEYewuitmEzdOvkWaVgb0rq1jpPUls2xXA6j/0nWhRC8Fr/CrMvOKaXMo\n'
    'vIMRM26mJrhp7vcul1fqekMCgYEAxrEKSDzSgNo0zypF+KT++rG9lqqUKKmgXD85\n'
    'hqlgohxyiETw4vPPzKyE1n2tGlnaRs4qhnpyIbHMtJQ37O6/7vfOYribM3/ULbDQ\n'
    'ZTWXoZbJyQdkyQS3CwlBVzZ7TO0DORaPDl5DnyjyjuJyP8dN+YbdldolJNIl0syf\n'
    'bP9mm/MCgYEAupqOfyAo7jyWK2H/COSGL25TFTz6jxZiKFIAVwBubi+QZNwt8KKQ\n'
    'ODfVKChIk7kDd/rs7FMPxWJSCG8nct5Z20u5/EOjcnMAKxwApNOBehcvxWbuULnK\n'
    'jXnn/yLr7nkiwn+9N6R8GC32Ijag5b3eqZIF8te2TVWvqoGgCNhwud0CgYBU7N8k\n'
    'OTsQcDQaSEtYF84UgVwzxf1F1BsC0tNXx5XSNK6PqEf9+ZBcP3EX7OfMV5OAqCZt\n'
    'DHE0DbcdiCzPTM0k6y5/68AKpxyd2vF4EQwauUTOdCaT9Tv3r6EKEfNp0fSKtiW3\n'
    'Uns80Fe80vVaZWniuc6EepVdw6T/EQ8jm5bUGQKBgBlzrKpgF/0olpjtjthhEwfk\n'
    'G4gjhCyupEAgxdPINxi4E8UUMqhiiGcqbc5n0J6AN8BZHAZZ4zOnFUQxJoTyAeG5\n'
    'k3DcOiz9BqJuncEVa+aVe1hXqaXH9QezLlRoo+Rm20i0ncCpuvV8eilGMITw4Vmy\n'
    'qAsLvNG/na/DsAjBF+94\n'
    '-----END PRIVATE KEY-----\n';
