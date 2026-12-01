# Asset Register for WebOS

Register equipment, record who holds it and when it is due back, and keep its condition, return history, and supporting documents together. Open **Office → Asset Register** in the integrated WebOS desktop.

Use **Save As** to create an editable `.assetregister` project in **My files**. Double-click the file there to reopen it. Signed-in projects belong to the owner's workspace. Anon can save and reopen projects for the lifetime of the guest session. Native exports include the original attachment bytes.

## Build and review

The WebOS editor runs the equipment lifecycle, project validation and editable register state in Rust compiled to WebAssembly. The JavaScript interface connects the module to WebOS Files. Signed-in saves validate the project and commit the normalized equipment, custody, site and attachment records with an accepted Files revision. My files generates that editable edition on open or download. Original attachments and archived revisions retain their exact bytes.

With Rust 1.100.0, the wasm32-unknown-unknown target, wasm-bindgen-cli 0.2.129 and Node 24.22.3, run:

```sh
cargo test --locked --manifest-path craft/Cargo.toml
npm ci
npm test -- --run
npm run build
```

The build produces the editor assets in `dist/`. Running the editor requires the WebOS Desktop document host, which supplies file dialogs, revision checks, and session storage. Designated WebOS accounts can use the private register on ksu.codes. The team preview adds working copies for managers and assigned workers. Physical phone qualification is pending. [Host contract, file format, and phone replay](WEBOS.md)

## Origin and license

HeyPuter supplied the AssetDesk scaffold and icons. The WebOS port supplies the equipment editor, lifecycle rules, and project validation. The upstream README describes additional features of the original project. [Pinned upstream source](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/assets) · [MIT license](LICENSE) · [Dependency notices](public/legal)
