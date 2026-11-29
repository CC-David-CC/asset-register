# Asset Register source blocker

The upstream import is src/assets and LICENSE from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e. The independent checkout also carries dev/puter-localhost.mjs from the same revision to resolve the original Vite configuration locally.

The Git tree contains README.md, icon-128.png, icon.png, index.html, package.json, package-lock.json and vite.config.js. index.html references /src/main.js. The Vite service worker plugin reads src/sw.js. Neither file, the source directory, the public runtime assets nor the described tests are present. npm ci succeeds. npm test exits 1 with no test files, and npm run build exits 1 resolving /src/main.js. The required register, assign, return and history controls cannot be built from this pin. The WebOS parent preserves the source gitlink and leaves the launcher and file associations unregistered.

The owner can unblock the port by supplying an approved revision containing the missing AssetDesk implementation and tests. Physical phone replay after integration is to register a disposable item, assign it, return it, save and reopen its history through My files, then repeat in one guest tab and verify guest expiry.
