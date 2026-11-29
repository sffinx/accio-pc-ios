// swift-tools-version: 5.6
import PackageDescription

let release = "https://github.com/apotocki/openssl-iosx/releases/download/3.5.9.3/"
let package = Package(
    name: "OpenSSL",
    products: [.library(name: "OpenSSL", targets: ["ssl", "crypto"])],
    targets: [
        .binaryTarget(name: "ssl", url: release + "ssl.xcframework.zip",
                      checksum: "f6ecde3149dff48e64cef808bba84ba4a65c1288a41b6052cfb3aee0549d7aa1"),
        .binaryTarget(name: "crypto", url: release + "crypto.xcframework.zip",
                      checksum: "90127a8ba406a3daae6eb17f152d0b144d8edeaea25d96f715c867a8ebd0ce6b")
    ]
)
