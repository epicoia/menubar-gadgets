# Menu bar gadgets for macOS

Four small menu bar apps (Swift + AppKit, no dependencies):

| Gadget | Shows |
|---|---|
| **TQQQ** | Live TQQQ price incl. pre-market and after-hours (Yahoo Finance, every 5 s) and today's change vs. yesterday's close as a whole percent, e.g. +7% |
| **ETH** | Live Binance ETHUSDT perpetual price, move since today's open in $10 steps |
| **BTC** | Live Binance BTCUSDT perpetual price, move since today's open in $0.5K steps |
| **Claude usage** | Claude plan usage: current session % and weekly %, plus tokens used / estimated left. The ✳ pulses orange while Claude Code is working. |

![menu bar](screenshots/menubar.png)

Prices are green at or above today's open (00:00 UTC daily candle) and red below it, and update every 2 s.
The icons stay where they are (macOS remembers their spot). Launch Claude, then BTC, then ETH, then TQQQ to get the order TQQQ, ETH, BTC, Claude; ⌘-drag an icon to move it.

<p>
<img src="screenshots/tqqq.jpg" width="300">
<img src="screenshots/eth.jpg" width="300">
<img src="screenshots/btc.jpg" width="300">
<img src="screenshots/claude-usage.jpg" width="300">
</p>

## Build

Needs the Xcode command line tools (`xcode-select --install`). Each build installs the app into `~/Applications`.

```bash
./BTCPrice/build.sh btc     # BTCPrice.app
./BTCPrice/build.sh eth     # ETHPrice.app
./BTCPrice/build.sh tqqq    # TQQQPrice.app
./ClaudeUsage/build.sh      # ClaudeUsage.app
```

Use "Open at login" in each gadget's menu to start it automatically.

## Claude usage gadget: sign-in

It uses the Claude Code login. Sign in once with `claude auth login`; on first run the gadget copies that login from the
Keychain into `~/Library/Application Support/ClaudeUsage/credentials.json` (readable only by you) and renews it there,
so macOS doesn't keep asking for your password. If it ever shows "Login expired", use **Reconnect** in its menu.

Token numbers come from the Claude Code logs in `~/.claude/projects`; "left" is an estimate based on the usage %.
