# Asset Register for WebOS

Register equipment, record who holds it and when it is due back, and keep its condition, return history, and supporting documents together. Open **Office → Asset Register** in the integrated WebOS desktop.

Use **Save As** to create an editable `.assetregister` project in **My files**. Double-click the file there to reopen it. Signed-in projects belong to the owner's workspace. Anon can save and reopen projects for the lifetime of the guest session. Attachments travel inside the project.

## Build and review

The published editor uses JavaScript and Vite. With Node 24.22.3, run:

```sh
npm ci
npm test -- --run
npm run build
```

The build produces the editor assets in `dist/`. Running the editor requires the WebOS Desktop document host, which supplies file dialogs, revision checks, and session storage. The integrated review desktop is local to surface16-2. [Host contract, file format, and phone replay](WEBOS.md)

## Origin and license

HeyPuter supplied the AssetDesk scaffold and icons. The WebOS port supplies the equipment editor, lifecycle rules, and project validation. The upstream README describes additional features of the original project. [Pinned upstream source](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/assets) · [MIT license](LICENSE) · [Dependency notices](public/legal)
