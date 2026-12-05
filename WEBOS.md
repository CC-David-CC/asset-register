# Asset Register on WebOS

The pinned HeyPuter/everything commit 4942b165249ac1bec4109063cee242824877309e supplies src/assets/README.md, both app icons, index.html, package.json, package-lock.json and vite.config.js. LICENSE is the repository's root MIT license. The upstream tree has no application source or tests. The prior source-only commit records that finding.

The WebOS implementation adds src/main.js, the Rust equipment lifecycle in craft/src/lib.rs, the interface in src/register.css, and tests/register.test.js. The interface covers the intake workflow with editable name, serial and location, dated assignment and return events, condition, notes, return due date, holder and attached local documents. The upstream README also catalogs facilities outside this implementation, including reservations, bulk processing and depreciation. Inventory and Fleet are separate overlap candidates.

Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build. Vite bundles the entry and local icon, MIT license and dependency notices. webos/app.json identifies the app and its extension. webos/index.mjs mounts the supported WebOS binary studio. Inside the frame src/main.js uses the existing viewer's mountJsonProject to prepare and validate the replacement register before switching files. The .assetregister file has app asset-register, version 1, a persistent project identifier, asset records and attachment bytes. Validation replays the history to check legal transitions and the returning holder, checks unique identifiers and serials and verifies the attachment encoding and sizes. The Files host owns accepted revisions, owner identity and temporary guest scope.

## Physical phone replay

1. Open Management → Assets & Inventory → Asset Register. Register a test item with a serial and location. Assign it to a test holder, choose a return due date and add a condition note. Record its return and attach a test document.
2. Save the register in Asset Register. Close it, sign in again and open it from the app. Check Available, the assignment and return history, holder, note and attachment. Use **Save as** for a practice copy, edit its location, save and reopen it.
3. Download the native backup and open the named `.assetregister` through My files. Try a stale save from a second app window and keep its pending changes as a separate project.
4. In Anon, register an item, save and reopen within the same guest tab. Check a fresh guest session does not list that file.

## English desktop qualification

Chromium 157.0.8103.38 ran the English editor from app commit `4dd5eea6fd9534d24bcd6bb1cc92d1e4fd0a4a0a` in the surface16-2 review host at `543a5372db7198daab3a2a7532509b359794dcfd`.

- Launched from Office, registered equipment, assigned it, recorded its return, added an attachment and saved through My files. A fresh signed-in session reopened the history and attachment. An edit changed the saved bytes and survived another reopen.
- Created and reopened a temporary guest file at a 390 × 844 emulated touch viewport. A fresh guest session could not see the earlier file.
- Changed the bound file in Files while an assignment was pending in the editor. Save detected the stale revision, preserved the newer file, and let the pending assignment be saved separately. The occupied Save As and invalid import checks also passed.
- Five JavaScript tests, one Rust test, and 119 shared Desktop and Files checks passed. Physical phone replay and other interface languages are outside this result.

The standalone equipment workflow includes repair, completed repair, loss, recovery, and retirement. These events record the time, condition, and a required reason. A loss during an assignment records the prior holder. Retired equipment keeps its attachment and history, and can still have its identifying details corrected. Use the equipment status filter for overdue loans, unavailable assets, or individual states. An item becomes overdue the day after its return date while the assignment remains open.

The current equipment view and CSV include condition. For a lost item, they show the last holder and the person assigned to follow up. **Assign follow-up** records a handoff while the item stays lost. **Record recovery** records the recovered condition. **Record replacement** links available equipment from the same register and closes the original item as replaced. The original item keeps its custody history and a link to the replacement.

## Regional work and phone replay

1. Add Tokyo with `Asia/Tokyo` and Los Angeles with `America/Los_Angeles`. Register equipment at each site. Assign both items with a return due date and compare their site and overdue filters.
2. Return an item before transferring it. Select its destination, enter the location detail and a reason, and check the two sites in its history. Assign it again and verify that the return date uses the destination calendar.
3. Filter by site, status, and name or serial. Export CSV and verify it matches the filtered report, including the site calendar day, due date, and overdue flag. Site definitions stay fixed once added so prior assignments and transfers retain their original calendar.
4. Attach a small test file, save and reopen through My files in a fresh sign-in. Repeat a small guest save and reopen and verify that a fresh guest starts with empty temporary Files.

## PostgreSQL project storage

The migrations in `server/migrations` install in numerical order after WebOS Files and its app-preview admission schema. Set the psql variable `files_role` to the existing restricted Files runtime role for migration 003. Migration 006 uses the generated Files codec and team support from Storage migrations 026 and 029. Signed saves go through the usual Files revision transaction. A failed import rolls back both the file and its relational facts.

Each accepted edition has one snapshot keyed by owner, Files item and revision. Equipment and sites each have a unique ID and list position within the snapshot. An event's key adds the equipment ID and history position. Loans store one holder and optional due day at assignment. Returns and assigned losses recover the holder from that loan. Registrations and transfers record site placement, so later events recover the correct site and transfers recover the prior site. Attachments have an independent order and ID within each asset. The attachment refers to immutable content by SHA-256, and exactly equal bytes can back several separately named attachments. This separation lets the database rebuild two assets' histories and documents without multiplying events or assigning a document to the wrong device.

The event and attachment lists are independent multivalued facts of `(snapshot, asset)`. The snapshot and stable ID determine each equipment or site row, with list position as an alternate key. The event key determines its timestamp, condition and note, and identifies any loan, placement or transfer detail. A site's name and time zone depend on its scoped site key. The attachment key determines its label, media type and content digest. Rebuilding the lists separately in their original order gives one copy of each fact even when an item has several events and attachments. The codec compares the rebuilt project to the submitted data inside the save transaction before Files accepts the revision.

Opened native projects preserve timestamp spelling, site references, equipment order, due dates and attachment bytes. Private reads require the signed-in subject's Files entry, the accepted revision and current app enrollment. The runtime receives only the scoped SQL reader. Team sharing uses migration 004 and the same Files service.

## Team equipment registers

A manager opens a saved register, chooses **Team projects** and selects an existing business, worker and permission. **Read** lets the worker keep a copy. **Edit** also lets that worker submit a saved change against the copy's accepted base revision. This shares the equipment, sites, history and attachments in the selected project. The manager can withdraw its grant independently of the worker's other projects.

A submitted working copy may correct equipment details, add equipment, append events and add attachments. PostgreSQL checks the complete native project and preserves each earlier event, attachment, site and equipment identity in its original position. Prior checkouts retain their borrower even when a different person records a repair. Files records the authenticated operator on the accepted revision. A duplicate submission returns its receipt. If the manager saved another revision or withdrew the grant, the worker keeps their private copy.

The team edition view exposes the existing snapshot's project identity to the WebOS team service. Equipment and custody facts stay in the app tables. Membership, project grants, local copy identity, the accepted base and submission receipts use the existing WebOS team relations. The gateway consults the app's registered edition view before enabling team commands.

Migration 005 rebuilds each device's history and attachments from that device's indexed rows. A 2,003-device fixture covers three sites, 6,009 events and 118 references to one attachment payload. The Files gateway retains its existing statement timeout.

Migration 006 registers the existing `.assetregister` format with the shared Files codec. A new signed-in save writes the equipment, custody, sites and attachment references to PostgreSQL. My files generates the editable document for the accepted revision. Original uploaded attachments and earlier archived project bytes retain their digests. The custody check still rejects a worker's attempt to rewrite earlier events or attachments, including when a saved working copy was created before the conversion.

Migration 008 registers Asset Register cleanup after Storage 045. A retired account's private registers, unissued drafts and unused attachments can be removed. Accepted work submissions retain the exact source and result revisions, including the authenticated custodian and original attachments. A current team reader can reopen the retired owner's archived register. Previously received working copies retain their own ownership.

Migration 007 exposes the same equipment codec through the signed-in app catalog. A title is attached to the immutable owner and item key. The saved edition keeps the same role, revision and custody checks for an app project or a named file. A manager can share a catalog register and a worker can take it and return equipment without a Files path. The worker's authenticated subject and accepted revision identify that contribution independently of the fictional holder in the custody history.
