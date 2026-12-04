# Asset Register for WebOS

Register equipment, record who holds it and when it is due back, and keep its condition, return history, and supporting documents together. Open **Management → Assets & Inventory → Asset Register** in the integrated WebOS desktop.

Sign in to save a register and reopen it from **Open** inside Asset Register. **Download** generates an editable `.assetregister` backup with the original attachments. Use **Import** to open that backup as a draft, or open an existing `.assetregister` project from **My files**. Anon can save and reopen temporary Files for the life of the guest session.

## Build and review

The WebOS editor runs the equipment lifecycle, project validation and editable register state in Rust compiled to WebAssembly. The JavaScript interface connects the module to the WebOS document host. Signed-in saves commit validated equipment, custody, site and attachment records with an accepted revision in PostgreSQL. The server rebuilds an editable edition on open or download. Original attachments and archived revisions retain their exact bytes.

With Rust 1.100.0, the wasm32-unknown-unknown target, wasm-bindgen-cli 0.2.129 and Node 24.22.3, run:

```sh
cargo test --locked --manifest-path craft/Cargo.toml
npm ci
npm test -- --run
npm run build
```

The build produces the editor assets in `dist/`. Running the editor requires the WebOS Desktop document host, which supplies file dialogs, revision checks, and session storage. Designated WebOS accounts can use the private register on ksu.codes. Managers and assigned workers can share and submit working copies through **Team projects**. [Host contract, file format, and phone replay](WEBOS.md)

## Origin and license

HeyPuter supplied the AssetDesk scaffold and icons. The WebOS port supplies the equipment editor, lifecycle rules, and project validation. The upstream README describes additional features of the original project. [Pinned upstream source](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/assets) · [MIT license](LICENSE) · [Dependency notices](public/legal)
