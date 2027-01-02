# Cross-Platform Setup — Oracle Monitor on Windows & macOS

_By digibyte-maxi (Oracle ID 17) · [@BaumerCrypto2.0](https://x.com/BaumerCrypto2_0)_

My [`oracle-monitor.sh`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/oracle-monitor.sh) started life on Linux because that's where my oracle runs. But plenty of DigiDollar oracle operators run their nodes on Windows or macOS, and they deserve the same Discord alerts when something goes sideways. This guide covers the two native ports I built to close [issue #11](https://github.com/BaumerCrypto/digidollar-oracle-tools/issues/11):

| Your platform | Monitor script | Config template |
|---|---|---|
| Windows 10/11 | [`oracle-monitor.ps1`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/oracle-monitor.ps1) | [`config.template.ps1`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/config.template.ps1) |
| macOS | [`oracle-monitor-macos.sh`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/oracle-monitor-macos.sh) | [`config-macos.template`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/config-macos.template) |
| Linux (VPS) | [`oracle-monitor.sh`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/oracle-monitor.sh) | [`config.template`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/config.template) |

All three are logic-identical: the same 14 health checks, the same heartbeat-based quorum counting, the same anti-flap cooldown + hysteresis, the same Discord embeds. If you've seen my alerts in #oracle-alerts, these produce the same ones. The only differences are the platform plumbing underneath.

What the monitor watches (all platforms): node process alive, oracle running and signing (`listoracle`), chain sync, peer count, consensus price freshness + degraded-network status, disk space, debug.log growth, memory, swap pressure, service status, node version, NTP clock offset, and network-wide quorum margin with MuSig2 session health.

---

## Windows Setup (PowerShell)

Works on Windows PowerShell 5.1 (preinstalled on every Windows 10/11) and PowerShell 7+. No dependencies to install — PowerShell parses JSON natively, so unlike the Linux script there's no jq requirement.

**1. Download the files.** Save [`oracle-monitor.ps1`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/oracle-monitor.ps1) and [`config.template.ps1`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/config.template.ps1) to the same folder, e.g. `C:\OracleMonitor\`. Keep the files encoded as UTF-8 **with BOM** — they ship that way from the repo. If you re-save them in an editor that strips the BOM, Windows PowerShell 5.1 will misread the encoding and the emoji in your alerts turn to mojibake.

**2. Create your config.**

```powershell
cd C:\OracleMonitor
mkdir $env:USERPROFILE\.oracle-monitor
copy config.template.ps1 $env:USERPROFILE\.oracle-monitor\config.ps1
notepad $env:USERPROFILE\.oracle-monitor\config.ps1
```

At minimum set `$DISCORD_WEBHOOK`, `$ORACLE_ID`, `$ORACLE_NAME`, and `$CLI_PATH` (the full path to your `digibyte-cli.exe` — typically `C:\Program Files\DigiByte\daemon\digibyte-cli.exe`). If you run the Qt wallet instead of headless digibyted, set `$DAEMON_PROCESS = "digibyte-qt"`.

**3. Allow local scripts** (one time, current user only — does not weaken machine-wide policy):

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

**4. Test it.**

```powershell
cd C:\OracleMonitor
.\oracle-monitor.ps1 -DryRun     # runs every check, prints to terminal, touches nothing
.\oracle-monitor.ps1 -Test      # sends a test embed to your Discord channel
```

Here's that test sequence in full — the second block uses `Stop-Process` to kill digibyted on purpose, so the `-DryRun` after it shows exactly how a real Node Down alert reads before you ever need one:

![Test and dry-run in PowerShell, including a Node Down alert example](alert-example-windows.png)

_The images in this guide are from June 2026 (DigiByte Core RC44). The commands are the same today, but the current output has more lines and newer wording. The [README examples](README.md#discord-alert-examples) show the current summary layout._

**5. Schedule it** with Task Scheduler:

```powershell
schtasks /Create /SC MINUTE /MO 5 /TN "OracleMonitor" /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\OracleMonitor\oracle-monitor.ps1"
schtasks /Create /SC HOURLY /MO 12 /TN "OracleMonitorSummary" /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\OracleMonitor\oracle-monitor.ps1 -Summary"
```

That's every 5 minutes for health checks (alerts only fire on problems and recoveries) plus a full summary every 12 hours.

**Optional — live stats window:** if you like having a console open that shows your oracle's status at a glance, run:

```powershell
.\oracle-monitor.ps1 -Watch                      # refreshes every 60s
.\oracle-monitor.ps1 -Watch -RefreshSeconds 30   # or your own interval
```

It redraws the full 14-check status block in place until you Ctrl+C. Watch mode never sends Discord alerts and never touches the alert state files, so it's completely safe to leave running alongside the scheduled tasks — the two don't interfere.

![Watch mode in PowerShell — full status refreshed every 60 seconds](watch-mode-windows.png)

**Laptop warning:** open Task Scheduler (`taskschd.msc`), find both tasks, and on the Conditions tab untick "Start the task only if the computer is on AC power." And remember — a sleeping PC runs no tasks. A monitor that's asleep is a dead oracle you don't hear about.

**Windows troubleshooting:**

- *"running scripts is disabled on this system"* → you skipped step 3.
- *Alerts show `âš ï¸` instead of emoji* → the BOM got stripped. Re-download the file from the repo, or in VS Code: bottom-right encoding indicator → Save with Encoding → UTF-8 with BOM.
- *Webhook test does nothing* → the script forces TLS 1.2 itself, so on a current Windows 10/11 this should just work. Check the webhook URL for typos and confirm your firewall allows powershell.exe outbound HTTPS.
- *Test email "sent" but it lands in spam or never arrives* → usually the From address, not the script. See [Email lands in spam or never arrives](README.md#email-lands-in-spam-or-never-arrives) in the README.
- *"could not query" on every check* → `$CLI_PATH` is wrong or the daemon isn't running. Test by hand: `& "C:\Program Files\DigiByte\daemon\digibyte-cli.exe" -testnet getblockchaininfo`.

---

## macOS Setup (bash)

Written for the stock `/bin/bash` 3.2 that ships with every Mac — no Homebrew bash needed. The only dependency is jq.

**1. Install jq** (one time): `brew install jq`

**2. Download and prep the files.**

```bash
cd ~
curl -LO https://raw.githubusercontent.com/BaumerCrypto/digidollar-oracle-tools/main/oracle-monitor-macos.sh
curl -LO https://raw.githubusercontent.com/BaumerCrypto/digidollar-oracle-tools/main/config-macos.template
chmod +x ~/oracle-monitor-macos.sh
mkdir -p ~/.oracle-monitor
cp config-macos.template ~/.oracle-monitor/config
nano ~/.oracle-monitor/config
```

At minimum set `DISCORD_WEBHOOK`, `ORACLE_ID`, `ORACLE_NAME`, and `CLI`. If `digibyte-cli` isn't on your PATH, use its full path in `CLI`. If you run the Qt app instead of headless digibyted, set `DAEMON_PROCESS="DigiByte-Qt"`.

**3. Test it.**

```bash
./oracle-monitor-macos.sh --dry-run    # runs every check, prints to terminal, touches nothing
./oracle-monitor-macos.sh --test       # sends a test embed to your Discord channel
```

**4. Schedule it** with cron (`crontab -e`):

```
*/5 * * * * /Users/YOURNAME/oracle-monitor-macos.sh 2>/dev/null
0 */12 * * * /Users/YOURNAME/oracle-monitor-macos.sh --summary 2>/dev/null
```

**Optional — live stats window:** `./oracle-monitor-macos.sh --watch` keeps a Terminal window open with the full status block, redrawn every 60 seconds (`--watch 30` for a faster interval). Like `--dry-run`, watch mode never alerts and never touches state files, so it runs safely alongside cron. Ctrl+C to exit.

![Watch mode in macOS Terminal — full status refreshed every 60 seconds](watch-mode-macos.png)

_June 2026 image: the current output has more lines and newer wording._

**macOS-specific gotchas — read these, they will bite you otherwise:**

- **Use the full `/Users/YOURNAME/...` path** in crontab. cron does not expand `~`.
- **Full Disk Access:** depending on where your datadir sits, macOS privacy controls may block cron from reading it. If checks that work in `--dry-run` fail from cron, add `/usr/sbin/cron` under System Settings → Privacy & Security → Full Disk Access.
- **Your Mac must be awake.** cron does not fire on a sleeping Mac. On a laptop, keep it on power with "Prevent automatic sleeping on power adapter" enabled (System Settings → Battery → Options), or run `caffeinate -s` in a spare terminal. A sleeping Mac = a silent monitor = a dead oracle you don't hear about.
- **Memory readings look high — that's normal.** macOS deliberately keeps RAM full of cache. The monitor computes used% from `vm_stat` (free + inactive + speculative pages count as available), and the default 90% threshold only fires under genuine memory pressure. Don't panic at 70–80%.
- **Test email "sent" but in spam or missing?** That is usually the From address, not the script. See [Email lands in spam or never arrives](README.md#email-lands-in-spam-or-never-arrives) in the README.
- **NTP check** uses one `sntp` query against `time.apple.com` and measures your real clock offset. If it reports desync, fix it with `sudo sntp -sS time.apple.com`. Oracle bundles are rejected past 3600s of clock skew — a drifting clock kills your signing.

---

## Same config, every platform

All three config files expose the same knobs with the same defaults: alert thresholds (`MIN_PEERS=3`, `MIN_DISK_GB=5`, `MEM_THRESHOLD=90`, `MAX_CHAIN_BEHIND=10`), quorum bands (`QUORUM_GREEN=12`, `QUORUM_YELLOW=10` — red and critical come from the chain's own `oracle_consensus_required`, never hardcoded), and the anti-flap controls (`QUORUM_COOLDOWN=30` minutes, `QUORUM_HYSTERESIS=3`). Escalation alerts always fire immediately; only recovery alerts are throttled.

**v2.7.0 adds the disk-safety knobs, same names on every platform:** `DISK_USED_PCT_WARN=80` (yellow disk band — closes #33), `DEBUG_LOG_WARN_MB=1024` (Check 13 debug.log watchdog, names any enabled debug categories in the alert), `DEBUG_LOG_ROTATE="yes"` / `DEBUG_LOG_MAX_MB=2048` / `DEBUG_LOG_KEEP=1` (safe auto-rotation — **default ON**, copy-then-truncate, blue card on every rotation, red card instead of rotation when free space can't hold the safety copy), and `PRICE_CHECK_EVERY=1` (run the loudest RPC — `getoracleprice`, one log line per block of the 24h price window, about 4,780 to 5,800 per call, with `debug=digidollar` on — every Nth pass). Full rationale and the measured growth numbers live in the [hardening guide's debug.log section](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/ORACLE_HARDENING_GUIDE.md#debuglog-growth-rotation-and-the-disappearing-disk).

**Platform truncation notes.** macOS ships no `truncate(1)`, so the macOS port truncates with `: > debug.log` — the identical in-place primitive for a file the daemon holds open. On Windows, if the daemon holds `debug.log` with an exclusive lock the in-place truncate is impossible from a second process: the monitor makes the safety copy, posts **one** yellow card naming the durable fix (`shrinkdebugfile=1` + a daemon restart, or removing the `debug=` line), and stops re-attempting until the file next drops under the threshold. It never crashes and never deletes anything. The full explanation of the quorum bands and anti-flap design is in the main [`README`](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/README.md).

**v2.10.0 adds a chain-vs-label check on every platform (#43).** If `NETWORK_LABEL` clearly names one chain and the node reports the other, the card gains a warning line and one yellow alert fires. The comparison is deliberately lenient: the chain value is matched exactly while the label is matched loosely, and a label that names neither chain (or both) is left alone, so a correctly configured box never sees it. v2.10.0 also documents the rule for coexisting with an external log rotator, which is that only one tool should own rotation. See the [hardening guide's cadence section](https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/ORACLE_HARDENING_GUIDE.md#running-logrotate-and-the-monitor-together-the-cadence-trap).

**v2.11.0 adds a report-only peer version census on every platform.** The summary gains lines under Peers that sort your node's peers by DigiByte Core version against a minimum, and one yellow alert fires when too few outbound peers are on the minimum or newer, debounced both ways. Same knob names on every platform: `PEER_VERSION_CHECK="yes"`, `PEER_MIN_VERSION` (empty = the Gitter bot's `MIN_ACCEPTED_VERSION` if set, else v9.26.6), `PEER_MIN_COMPAT_OUT=4` and `PEER_DEBOUNCE_PASSES=2`. It never disconnects or bans a peer. On Windows, `-Watch` shows the lines but never advances the alert, the same as `-DryRun`. Details in the [README's v2.11.0 section](README.md#v2110-peer-version-census-report-only).

**v2.11.1 makes a healthy summary read green on every platform.** The census becomes one check line (`✅ Peers on v9.26.6+: 16 of 20 outbound, 13 of 19 inbound, plus 2 wallets`) and one blue version list (`ℹ️  Peer versions: v9.26.4 (1) · v9.26.5 (9) · v9.26.6 (3) · v9.26.7 (26)`). Two new knobs, same names everywhere: `PEER_VERSION_DETAIL="yes"` (`no` hides the list) and `PEER_VERSION_MAX=6` (`0` = every version). MuSig2's normal phases show ✅, the DD economy line carries the node's own health verdict when the daemon reports one, and prices print with six decimals. The Windows port formats prices and totals with InvariantCulture, so a comma-decimal locale still prints a decimal point. All three platforms print the new lines byte for byte the same. Details in the [README's v2.11.1 section](README.md#v2111-a-green-card-when-the-network-is-healthy).

**v2.11.2 swaps ℹ️ for 🔵 on every platform.** Lines where nothing was judged now start with 🔵, because ℹ️ is hard to tell from ✅ in an email summary. On macOS (and Linux) the SMTP login and the Discord webhook URL now reach curl on standard input instead of its command line, so `ps` never shows them; the Windows port already kept both inside the PowerShell process. `--test-email` / `-TestEmail` now points to the README section on mail that lands in spam. The DD economy line no longer warns during the routine wait for each oracle epoch's signed price; it reads 🔵 instead, on every platform. Details in the [README's v2.11.2 section](README.md#v2112-a-clearer-info-icon-and-no-secrets-on-a-command-line).

**v2.11.3 quiets the outbound peer alert on a thin pool, on every platform.** The alert now needs at least one outbound peer below the minimum: the threshold is capped at the number of outbound peers your node has, so a testnet node holding 3 of 3 current outbound peers stays ✅. No config change. `--dry-run` / `-DryRun` prints `(capped at N outbound)` beside the threshold when the cap applies. Details in the [README's v2.11.3 section](README.md#v2113-no-peer-version-alert-when-every-outbound-peer-is-current).

**v2.11.4 alerts when the node is running but not answering, on every platform.** After `RPC_FAIL_PASSES=3` failed 5-minute passes in a row, one red `Node Not Answering` card goes out, and one green card when the node answers again. It covers a long load after a restart, a hung daemon, and a machine running two nodes where auto-detect found the other one. If you run two nodes, also set `DAEMON_PROCESS` in each config to that node's own binary name. The Linux and macOS cards quote the error from `digibyte-cli`; the Windows card does not. Details in the [README's v2.11.4 section](README.md#v2114-an-alert-when-the-node-is-running-but-not-answering).

**v2.11.5 keeps Discord cards that could not be delivered, on every platform.** If Discord or your connection is down, the card is saved in an `outbox` folder beside your config and a later 5-minute pass sends it, oldest first, for up to 24 hours. That needs the 5-minute job: the 12-hour summary never empties the outbox. The red `Oracle Not Running` card now needs `ORACLE_FAIL_PASSES=2` failed passes in a row (`1` = the old behavior, `0` = never). `--test` / `-Test` reports what Discord answered. The Linux and macOS cards quote the error from `digibyte-cli`; the Windows card shows its exit code. No config change is needed. Details in the [README's v2.11.5 section](README.md#v2115-no-lost-discord-cards-and-no-red-card-for-one-missed-answer).

Switching any platform from testnet to mainnet is one config line: drop the `-testnet` argument (`$CLI_ARGS = @()` on Windows, `CLI="digibyte-cli"` on macOS/Linux). Set `NETWORK_LABEL` to match, and the new check will tell you if you miss a step.

## A note on parity and testing

I built these as faithful ports, not rewrites. The quorum state machine, the alert text, the band logic, the state-file format — all identical to the Linux original, so the scripts can be diffed side by side and a fix to one is a mechanical fix to the others. Version strings track the Linux release with a platform suffix (`2.11.5-win.1`, `2.11.5-macos.1`) to make the lineage explicit. A suffix can run ahead of the Linux number when a platform-only fix ships between releases, as `-win.2` did after v2.7.1. Both ports also carry a `watch` mode (live refreshing console dashboard). A unified Python version that replaces all three remains on my roadmap as v3.0 (tracked in [issue #11](https://github.com/BaumerCrypto/digidollar-oracle-tools/issues/11)).

Testing status, honestly stated: the macOS script's logic has been exercised end-to-end in a harness with mocked macOS commands and canned RC44 RPC responses — every alert path, every recovery, the one-shot dedup, and the full quorum anti-flap state machine (escalation, hysteresis dead zone, cooldown suppression and expiry, empty roster). The PowerShell port follows the same verified logic line for line and has been hand-audited against the known PowerShell 5.1 traps. It has also run in the field: an operator running it under Windows PowerShell 5.1 against a live mainnet node reported the quorum parse bug fixed in v2.7.1-win.2 ([#38](https://github.com/BaumerCrypto/digidollar-oracle-tools/issues/38)). The macOS port has no field report from a real Mac yet, so that's where you come in. I run the Linux script in production on my own oracle (slot 17); if you run one of these ports and something misbehaves, [open an issue](https://github.com/BaumerCrypto/digidollar-oracle-tools/issues) or ping me on Gitter (digibyte-maxi). Field reports from real Windows/Mac oracle setups are exactly what these need next.
