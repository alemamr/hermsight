#!/bin/sh
# Fails if anything in the project could track, log or phone home. Runs in CI on every change, so the promise can't quietly break.
cd "$(dirname "$0")/.." || exit 1
bad=0
fail() { echo "✗ $1"; [ -z "$2" ] || echo "$2" | head -8 | sed 's/^/    /'; bad=1; }
none() { r=$(eval "$2" 2>/dev/null); [ -z "$r" ] && echo "✓ $1" || fail "$1" "$r"; }
APP="App Share Notify Shared Widgets HermsightKit/Sources"

none "No third-party packages" "grep -nE '\\.package\\(' HermsightKit/Package.swift"
none "No analytics, crash-reporting or advertising code" "grep -rniE 'firebase|crashlytics|\\bsentry\\b|mixpanel|amplitude|segment\\.(io|com)|appsflyer|adjust\\.com|datadog|bugsnag|posthog|telemetrydeck|AdServices|AppTrackingTransparency|ASIdentifierManager|SKAdNetwork|MXMetricManager' $APP bridge/hermsight-push relay/*.mjs | grep -v 'test.mjs'"
none "No logging in the app" "grep -rnE '(^|[^A-Za-z.])(print|debugPrint|dump|NSLog|os_log)\\(|Logger\\(|OSLog' $APP --include=*.swift"
none "No logging in the relay" "grep -nE 'console\\.(log|error|warn|info|debug)' relay/core.mjs relay/worker.mjs"
grep -qE '^enabled = false' relay/wrangler.toml && echo "✓ Relay request logging is off" || fail "Relay request logging is off"
none "The plugin never logs text or tracebacks" "grep -nE 'exc_info|_LOG\\.[a-z]+\\([^)]*(body|title|answer|command|user_message)' bridge/hermsight-push/*.py"
none "Nothing to buy: no store code" "grep -rnE 'StoreKit|AppTransaction|SKPayment' $APP --include=*.swift"
# One web view of its own, for the pages Hermes makes. It gets their files from the person's own computer and nothing
# else. A link the person taps opens in Apple's browser view, which the app can't see into. One file may show it. A page
# on the computer the app is connected to fills the screen instead, held to the one address it came from.
ROOM=HermsightKit/Sources/HermsightKit/PageRoom.swift
LINK=App/Views/LinkCard.swift
OWN=App/Views/OwnPageView.swift
none "No web views but the two sealed ones, and no remote images" "grep -rnE 'WKWebView|WebPage|ASWebAuthenticationSession|AsyncImage|import WebKit' $APP --include=*.swift | grep -vE '^($ROOM|$OWN):'"
none "Links open in Apple's browser view, from one file" "grep -rnE 'SFSafari|import SafariServices' $APP --include=*.swift | grep -v '^$LINK:'"
none "Nothing about a link is fetched or handed over before the tap" "grep -nE 'prewarm|SFSafariViewControllerDataStore|activityButton|LPMetadataProvider|URLSession|[oO]nAppear|\\.task' $LINK"
for must in 'websiteDataStore = WKWebsiteDataStore(forIdentifier: place)' 'userContentController.add(rules)' '"Content-Security-Policy": PageRules.policy' "'RTCPeerConnection'" '.linkActivated { room?.leave(url)'; do
  grep -qF -- "$must" $ROOM || fail "The page viewer is still sealed" "missing: $must"
done
for must in 'websiteDataStore = .nonPersistent()' 'userContentController.add(rules)' 'if OwnPage.stays(to, on: page) { return .allow }' 'guard type == .microphone, f.isMainFrame'; do
  grep -qF -- "$must" $OWN || fail "The view for the computer's own pages is still sealed" "missing: $must"
done
none "And it tells the page nothing" "grep -nE 'evaluateJavaScript|callAsyncJavaScript|WKUserScript|addScriptMessage|setValue\\(|HermesTokens|TokenStore' $OWN"
grep -qF 'if isOwn {' $LINK || fail "Only the computer's own pages fill the screen"
grep -qF "\"default-src 'none'\"" HermsightKit/Sources/HermsightKit/PageRules.swift || fail "The page viewer is still sealed" "its policy no longer starts from nothing"
none "No shared network session, cookies or caches" "grep -rnE 'URLSession\\.shared|URLSessionConfiguration\\.default|HTTPCookieStorage' $APP --include=*.swift"
for f in $(grep -rlE 'URLSession\(configuration' $APP --include=*.swift); do grep -q 'ConnectionLedger' "$f" || fail "Every connection is listed in the app" "$f"; done
# The project's own website, only where its links are written.
SITE=$(sed -n 's#.*"site": "\(https://[a-zA-Z0-9.-]*\).*#\1#p' Config/public.json)
# Apps.swift lists other apps' servers. The phone hands one of those addresses to Hermes and never opens it.
none "Only expected addresses" "grep -roE 'https?://[a-zA-Z0-9.-]+\\.[a-z]+' $APP --include=*.swift | grep -v '/HermsightKit/Apps\\.swift:' | grep -vxF 'App/Support/Links.swift:${SITE:-none}' | sed -E 's#^[^:]*:##' | sort -u | grep -vE '^https://(hermes-agent\\.nousresearch\\.com|apps\\.apple\\.com|ntfy\\.sh|hermsight-relay\\.hermsight\\.workers\\.dev|github\\.com|([a-z]+\\.)?example\\.com|your-mac\\.tailnet\\.ts\\.net)\$|^http://127\\.0\\.0\\.1'"
none "Dictation stays on the device" "grep -rn 'requiresOnDeviceRecognition' App --include=*.swift | grep -v '= true'"
python3 - <<'P' && echo "✓ Privacy manifest: nothing collected, no tracking" || { echo "✗ Privacy manifest"; bad=1; }
import plistlib,sys
p=plistlib.load(open("App/PrivacyInfo.xcprivacy","rb")); sys.exit(bool(p["NSPrivacyTracking"] or p["NSPrivacyTrackingDomains"] or p["NSPrivacyCollectedDataTypes"]))
P
# New files count before they are committed, so a slip shows up on this computer before CI sees it.
FILES="git ls-files -z --cached --others --exclude-standard"
none "No personal details in the project" "$FILES | xargs -0 grep -lE '/Users/[a-z]+/|@privaterelay|tail[0-9a-f]{6}\\.ts\\.net' 2>/dev/null | grep -v privacy-check"
none "No keys or secrets in the project" "$FILES | xargs -0 grep -lE 'BEGIN (EC )?PRIVATE KEY-----[A-Za-z0-9]|AuthKey_[A-Z0-9]{10}\\.p8' 2>/dev/null"
if [ -n "$1" ]; then # a built Hermsight.app: what it really links
  for b in "$1/Hermsight" "$1"/PlugIns/*.appex/Hermsight*; do [ -f "$b" ] && none "Only Apple frameworks in $(basename "$b")" "otool -L '$b' | grep compatibility | awk '{print \$1}' | grep -vE '^(/System/Library/|/usr/lib/)|^@rpath/Hermsight[A-Za-z]*\\.debug\\.dylib\$'"; done
fi
[ $bad = 0 ] && echo "Privacy check passed." || { echo "Privacy check FAILED."; exit 1; }
