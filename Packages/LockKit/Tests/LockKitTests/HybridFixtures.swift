import Foundation

// Stored hybrid (X-Wing) vectors. `lockedFile` was produced once by LockKit on macOS 27 (CryptoKit), `swiftCryptoLockedFile`
// once by LockKit built against swift-crypto 4 (BoringSSL, the Linux backend; built on macOS with swift-crypto's
// `development` switch and CryptoKit disabled). Both are decrypted on every device with X-Wing, so the two implementations
// read each other's files. The HPKE ephemeral key is random inside the
// library, so the locked file is stored, not regenerated. The key file is deterministic (fixed seed, kid, salt, nonce and time)
// and is compared byte for byte on devices with X-Wing. The seed and the first 24 bytes of the public key are the X-Wing test
// vector of draft-connolly-cfrg-xwing-kem; see `Packages/LockKit/README.md`.
// swiftlint:disable line_length
enum HybridFixtures {
    /// Key ID of the key file below (the random chunk `40 41 ... 4f` in hex); the stored locked file is encrypted for it.
    static let kid = "404142434445464748494a4b4c4d4e4f"
    static let seedHex = "7f9c2ba4e88f827d616045507605853ed73b8093f6efbc88eb1a6eacfa66ef26"
    /// First 24 bytes of the public key derived from the seed (the draft test vector).
    static let publicKeyPrefixHex = "e2236b35a8c24b39b10aa1323a96a919a2ced88400633a7b"
    /// `LockPublicKey.fingerprint` of the key file below; computed independently with Python `hashlib`.
    static let keyFileFingerprint = "b6cd e2a6 740f b656 1ccd 5682 0638 578b"
    static let plaintext = Data("Note62 hybrid vector\n".utf8)

    static let lockedFile = #"""
        N62LOCK 1
        {"alg":"AES-256-GCM","kid":"404142434445464748494a4b4c4d4e4f","wrap":"HPKE-XWING","encKey":"fbpO0iin3jGrbT5YQfK3An0tFTiJRbrDyiPSxyRooycT8bQxrsxrMDOn9n1ae869feadSEapPsOHgJ+GQbMPsQErolj9/Sjw6/E8E+Sk9HkS9g7Zb/HXANiWqIA6Xb+g0Q6+wuKgVtkuH/cz5cdq64XLHihiKXzpUTGN2Rm5NzR6nBJCs+7pAsguOk7MjCgBWJsJbAMFBNtGmQuoqjmqqBI5n9lVwMt9GIppG7G+Ft0pign9qMlbcFydyTh6TcJpNHzv0W2ak824PwPzlFbv5fvP13dF3uhrkLGBXHljf/9R23a397yipeK1YZ5/d+L4lJAic8AcgNV9ILXeLVrIG5QvTB9ccTUrB0b9U6Su0AdUkPgRZQV6XfeAZErg5CnRc/Oz/9/XswBfpQWmOpTVe3RfavlrKF2glpEhOpTlo+GsbD73XQYHydAVKKBR67VT8od0yqlB5MGDE/c/MYdd6055I81QzsFrtpcczwALUaLRliu40rKCo/cZWzrdE5lK0A5mhSfSYzI/FC1mkA58hedESIoFyWqsYoyz3ll9vhoJua8iw6R40YSAktw1n+rl6YEBSCS2IFBGrOsbrAMkBnNGYded5cTVdmEFVs1ngDMES6FcqfR6LmtRCj9H61mZ5p8WxEUqeu5OOiLNINq9rmgGhJbMDF5HmPHUnTAeQJruYPY0IprpVWSXY7sdtnfUC5oTJ84C5Pm9qRN7rcazRZbCB+/pwdnkhBldPQrgfx8tVHRQwv0D9pnKmdL0Kw/hg4XYHqzBs8HrgeAp7eX3olaFb25vnM+iVnCl/N90Lltpj9WsO1Vh2jSy5dyLAh2CNOCvJntaqfJTLLb6Ml1JrxmY8qFmRbAeddCiP++p9FdjLleQoiLecD7M8zXMpEPXUs9k7HspuHjRR+YqOGNip73CudU0vbicf99OLgoDvAKOkXU2c121g6zy0f530XTOWW1gLZNAfFcYx+MwfIqc88r2r0V+B9UGoDXY5wQwXZH/4AltlXQpgfeenBe95ISXrcXbTS+bsCPvLPzvC+JFREMkvvys5tQ00WNjj+AwKTW7aNoCL4vH85DrSLcDKDrnrYAvkyeudcU1n5JJdop3jCxbb9YPoSU/RoyN0rIRh8ohTE267pSiP8fIKwPZ286KUoCASgEAK/D9YSgMfqVpXYoi8VkZVEZ9eCUr2irGfrH4Xoz8pVIcWINRGSg+lHZAbGDVMD4i+10eHN+/3mZGKDtNe3cA1Fn4WDZD4fojwfPZIMYI6RdKlJw0h2I+JbCeT8N5Ek2PUouYkEQi5dZ9VX4OCfT06FqjxSrNDd+FIMPQ8h09lqP3QIve/7UqD2bilN9dNO7cUu33MbA2QjXMDipr1ovzE8n15IfqTfbr1Z57nW0246zfKiXeVdkfywwAuisjmNaMI4ph1vWDa6T1XORLYzmN+sQzHnilvzyJngQH3j9vetxgFdYn5ffm1nBlP7sZY59iQwSzqdWvLD+CCRPiCH7U0VBZg3/026k6ugGPOKKQOmsgvjlMgGrgT9vULNOVst1E9y7rYxu3W6Oshw==","nonce":"ljuWA7WYEzTg03/J"}
        2plN1QRMy9oL4VDqlOkTH4DkjLcJ5U3FsGdEKMPywBs/011y5A==
        """#

    static let swiftCryptoPlaintext = Data("Note62 hybrid vector (swift-crypto)\n".utf8)

    /// Locked to the same key pair as `lockedFile`, produced by swift-crypto 4 instead of CryptoKit.
    static let swiftCryptoLockedFile = #"""
        N62LOCK 1
        {"alg":"AES-256-GCM","kid":"404142434445464748494a4b4c4d4e4f","wrap":"HPKE-XWING","encKey":"2hyhIefSGf4KLb/qwp7bABCJdvEZ9YbcgzzLgtHiqzWgPqxVapx8NBRLSVps5VJt5UcY1aBTUe24MbzZlSD/u/PvseSLkLM31WL6xdwbPYmG+7jzrIjvkcqAn3gRVvHWAjCgerQvIbkmhyeFpny0KYthz37/uu2nbEN2kEBJfhW9OjJd5FCq2l3ZIw8YdXAx4dEiyq3ToGnUgwiMGLW0CdZzfk+hGA7vejMslyHukN85Ae816E3FqwIrCwk+05T2oEsb/v75p0bI91SYAHNqne5/fp9P3x/31Vq4bgwlnfG84MtGJ9yXiCtAVadpIX+ejmW8yKi0PrYODoVsxDJthi+DbMhXO3L3/43tk/3zI6/oekXPP4ulDY2VzhKEW6tzLA17Va1NcJVWWoBIasb/ycgpbhr6AER+GUH87DG3jp9OyIRcO4/MIPjNqT4OUgmThbQD9Jtkysc9CWr5CW+cGvKEBbWM73AefhuTnwBfDVFix1mBIU3LhesdJqosFli2uuO2tW/DeB/Xq+iwfflpMNgm5nLgFF4qcZl3jli3wA0j/i/LJXnyGWPhXyK4hNl+3apKsGR/w0Eso6FhOxyC5ju0rg5VY79+Mqg8koPxF3OwmQyYgWi003ILmzYhyV/iycj9NRWCy9+JYhaEtaF4Nd/+Arh2E11VfxSS/9U/zndb2u9tfsXlP5uAaBLBJi6nSBCCUaXRO6RpNqt9dEETjwU+eW9BFGzOHkCv9s5mjUFH1LWK/NT9HzDloyr5D/5630rHidFd7UcNCXd98U1bUFGkr57uSjBVcr2owUdUBxPU1bJBTcihDVkLSU2C43Xg/IIkJBMHqn8LvG/JHvuyMMJ7Ntj+tjjJBw4aH4dAaC/MoTKqHRpiIy6vAtLriRwair7YJc0pt4lZb503bml0FvyCW02xZhlX4plVQ33xAcFrimgKTT/p3iuHYjkTpMH/vIvUklnHBMQrmdbE94LHXGgSikwdtwDZzYeN5LYO+1PG5jdFiRVS2/Tw0uTcjuqCXCiowOmhiCsKrHiiWUgmcrEm/9hYJlJMzeL72xvfSTHeDktIWDKK6YBbx2+cdb//URf+0P3b1bjPtkPhyS8yq6HDRYlHvOGiMIo1LePMuTAFup0UM+POLx1uuyr/+knKPgtmBgl0bgI8VvSNesrmk+GqBjbnItR/sPw5hzgstelq/ln6XHT4AwNbomQF7pOqLsC829z4f56/78Cn4RHzfcN4rLkhIFXs6P6tfzR/ciuJC2twwVKnZL64NQ5TWxC3vjJoh5BlanZUDWnuwv/O4RVt73yEoWyqHtYVTi1rg6VqHZV6huxAncjzJrteFTN1Mq9XhOsijoPWqNQVaALNj7Nam9tMjQ4Wn18GhRvl2yq5oD6rxa6mNbQKeLq5TNClSgXXf4RO0UzqYO96P9SBAjHOUgKHdJkNxRSEESaq31TOvetWpCVgUMGvtiXhefd3MQDNWC1toAQdJ/jxwnYUBH5kk67Jw5d7N9V5iKYWqtHdcP4dp5Ovgn7D5C9Swt90GfmkamrXNhToaZVtStKOjg==","nonce":"tphBtnvliV1BOVvU"}
        +Ge97pV6iIk3W2AWBoMzuC//2qjlzZmjPaCwJqcIdgR/ssWTFiJbvjFNlhinWFj66GPU/Q==
        """#

    /// `Fixtures.newKey` style pair of the seed above: `create(password: "pw", suite: .hybrid, ...)` with the random chunks
    /// `seed`, `40 41 ... 4f` (kid), `b0 ... bb` (wrap nonce), Argon2id t=5, m=8 KiB, p=1 with salt `10 ... 1f`, time 1 800 000 000.
    static let keyFileJSON = #"""
        {
          "createdAt" : "2027-01-15T08:00:00Z",
          "kid" : "404142434445464748494a4b4c4d4e4f",
          "passwordWrap" : {
            "kdf" : {
              "alg" : "Argon2id",
              "iterations" : 5,
              "memoryKiB" : 8,
              "parallelism" : 1,
              "salt" : "EBESExQVFhcYGRobHB0eHw=="
            },
            "wrap" : {
              "ciphertext" : "zMYXdXqCSdhHrIkeEPQs1qyOaWded/zH24S9NqMvvS6JuOINhQ9egSs6mVz8Ih91",
              "nonce" : "sLGys7S1tre4ubq7"
            }
          },
          "publicKey" : "4iNrNajCSzmxCqEyOpapGaLO2IQAYzp7BxMXE/wUsrWxnPw9pfoaksSfJVE+D9MNaxYRyauWNdcIZyekt9IdNCROZpac8Vs7KnhTKfYbCWsnfqA3ODR5prVW3nIx/kt/qcmsJMBpmgAYpSU0AbrPqQXKgWVz5WotLgZ+m3KHUzuhOpN97bMfpEus7UB2mSNhADSuMeYZoXAkUZmzxcOYZIWf4bTJcXoHwwSVvfuYoKACzPVsEobO9QQd7ePETPFr9WLHRIUYAms9i5lAaAq9OKFXX9J7WNoGO/rDLDnDCGk3TAXBrrGJi2swPMaL5FU0buCvaZY2IkoUjKKuoQRjERxwn2m2nHDOhTh0ZpjExgqa7wAwx5JM7sQqXTaBb1RerhMpNGCzrLN+oOE9cOSqeGhto5ioOXwI6vloghE/5Pe61NpAsFAeHHU+/nMFPIcBToZhwzCZr+i+3kFKWxqifYOSs+Ex6acMEFWHgkDK0PQNX+PN+FI26tl+KpdEg2OygIyq/VFs0lBSxcNiVDwlF+Ss0OYOwHFjAJtkJfwyJ3rO5xwkurU+2fKedMZqCjVklVmY12uWqai1DRY1pNemfrQt9WRNMwRXKTqAQvU8x6aSiPF+1Vgn6Cso6CZlqGoU+9lmReyoFywET4O8DYwLTIYmmFYxyoevgpBo8TWJY8szNmTKSCdjujs7sghXf5umrGLCX3ZZJ0O2S+UZMXcUy0ECy3svmiWytPBhXeMd7NnKVQJtbaC2URGxb+Uv7tikh+FERiptupNyj1ALb/xJ5RVWnvJf7Rev9SBQc2glNSWGD1i+O+YclkYEpqyBTmk1WWQCpSCkZws9KEMYhmWT0VpLsBw14+WH7gxn0ogNbyQH+3pwcSuDjeuWxde/K0S89gOMy+M/vPUaVKWE/pAIPJHHptQ9T7FfSMYML9ZuCoqtStZOXEK7iHfA6+wrXjh8ipiP3CO+ueFsh1d4HgoUmcYeE4wh8hbCnQdpeYccqmlCuvwJBUS+6ZtUsWy5qaNk1iRtn0LM5TxmtZxFyPmukpmnXRUYDDyVIVGpG3oQdyQp3Ey65vzGIvqAGMY0OfiQYwuZKNtrt/lDiuQGXtNNc9SG8/UvkPCAfciN/djHKOlU8aw1wGwADOQaBYJYDju1e2cpcokKxeeYjnhQZXEW8bV9CAmq7ewL7eGuFIFIMRxvfjFzRuUYn7jNY1uYb4wL3SdkHFhLd4s6kRqAvhyWkquOG7sSg5VzzOGd8YO0WDW7tVBS+fxmoWeO8qNt6nhBHmyNYFAbTmBZLRNpipQ7UJGF25EuLqEL4GFxI2syfHFxYJTJZKaLAzd/UToFvNmcHzRlg7sFKXehChKt/HWANOVhfaTBJ2WF5XdOHzuZeLCdDpxE07yGFRxDqtGFcScXNAIjrDgdIRUKBClOl7sTu9ohtaGCttqWnhmn/QcnN/qOiApTwkKOPQSbfSGXQFKW3bNhkSp7z0gnztYR0Men2hBN3kMiCVM59kph1bsQj/C/TXgMrlCfsiwlaRQZP/c0kEJYEjfVIoKIJO4739B/sD8flC0uoXn+ci8GzAPeW2mFntsG7/OJsn3OWYRFcCFiI1k9S6MtmrrIzQSQQO9lNA==",
          "suite" : "XWING-MLKEM768-X25519",
          "version" : 2
        }
        """#

    static var seed: Data {
        Data((0..<32).map { UInt8(seedHex.dropFirst($0 * 2).prefix(2), radix: 16) ?? 0 })
    }
}
// swiftlint:enable line_length
