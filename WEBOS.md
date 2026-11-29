# Asset Register on WebOS

The pinned HeyPuter/everything commit 4942b165249ac1bec4109063cee242824877309e supplies src/assets/README.md, both app icons, index.html, package.json, package-lock.json and vite.config.js. LICENSE is the repository's root MIT license. dev/puter-localhost.mjs was copied from the same pin while reproducing the original build failure. The upstream tree has no application source or tests. The prior source-only commit records that finding.

The WebOS implementation adds src/main.js, the equipment lifecycle in src/register.js, the interface in src/register.css, and tests/register.test.js. The interface covers the intake workflow with editable name, serial and location, dated assignment and return events, condition, notes, return due date, holder and attached local documents. The upstream README also catalogs facilities outside this implementation, including reservations, bulk processing and depreciation. Inventory and Fleet are separate overlap candidates.

Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build. Vite bundles the entry and local icon, MIT license and dependency notices. webos/app.json identifies the app and its extension. webos/index.mjs mounts the supported WebOS binary studio. Inside the frame src/main.js uses the existing viewer's mountJsonProject to prepare and validate the replacement register before switching files. The .assetregister file has app asset-register, version 1, a persistent project identifier, asset records and attachment bytes. Validation replays the history to check legal transitions and the returning holder, checks unique identifiers and serials and verifies the attachment encoding and sizes. The Files host owns accepted revisions, owner identity and temporary guest scope.

## Physical phone replay

1. Open Office → Asset Register. Register a test item with a serial and location. Assign it to a test holder, choose a return due date and add a condition note. Record its return and attach a test document.
2. Save as a .assetregister file in My files. Close the window. Sign in in a fresh browser session, open the file from Files, and check Available, the register/assignment/return history, holder, note and attachment. Edit the location, apply the change and save. Reopen and check the edit.
3. Try saving a pending change over a separate occupied name with Save as. Verify both named files and the pending change are preserved. Save it to a free name.
4. In Anon, register an item, save and reopen within the same guest tab. Check a fresh guest session does not list that file.
