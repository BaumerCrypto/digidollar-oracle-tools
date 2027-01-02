#!/bin/bash
###############################################################################
# oracle-monitor.sh — DGB Oracle Health Monitor with Discord + Email Alerts
# Version: 2.11.5
#
# Monitors oracle node health and sends Discord webhook and email
# notifications when issues are detected. Designed for cron job execution.
#
# Author & Oracle: digibyte-maxi (ID 17) — VPS | @BaumerCrypto2.0 | https://x.com/BaumerCrypto2_0 - July 2026
# SPDX-License-Identifier: MIT
readonly SCRIPT_VERSION="2.11.5"
#
# SETUP:
#   1. Copy this script to your VPS: ~/oracle-monitor.sh
#   2. chmod +x ~/oracle-monitor.sh
#   3. Create config: mkdir -p ~/.oracle-monitor && cp config.template ~/.oracle-monitor/config
#   4. Edit config: Set your Discord webhook URL, oracle settings, and
#      (optionally) email settings — see the EMAIL section in the template
#   5. Test it: ./oracle-monitor.sh --dry-run
#   6. Test webhook: ./oracle-monitor.sh --test
#   7. Test email (if enabled): ./oracle-monitor.sh --test-email
#   8. Add to cron: crontab -e
#      */5 * * * * /home/YOUR_USER/oracle-monitor.sh 2>/dev/null
#      0 */12 * * * /home/YOUR_USER/oracle-monitor.sh --summary 2>/dev/null
#
# FLAGS:
#   (none)     Normal health check — alerts only on problems/recovery
#   --summary  Full status summary — always sends to Discord + email
#   --dry-run  Runs all checks, prints to terminal, skips Discord + email, no state changes
#   --test     Sends a test embed to Discord to verify webhook
#   --test-email    Sends a test email to verify SMTP settings
#   --config /path  Use alternate config file (enables dual-instance monitoring)
#
# CRON SCHEDULE:
#   */5 = every 5 minutes for health checks (alerts only on problems)
#   0 */12 = every 12 hours for a full status summary (always sends)
#
# CHANGELOG:
#   v2.11.5 — No lost Discord cards, and no red card for one missed answer.
#          (1) An alert was marked as sent before the card went out, and
#          curl's result was thrown away. If Discord or my connection was
#          down at that moment the red card was gone for good, and the next
#          thing in the channel was a green "recovered" card for a problem
#          nobody had heard about. discord_post now checks the answer. On
#          no connection, HTTP 429 or HTTP 5xx the card is saved in
#          STATE_DIR/outbox, and the next 5-minute passes send it, oldest
#          first, for up to 24 hours. While a card waits, new alerts queue
#          behind it, so a recovery never arrives before its alert. Any
#          other refusal (a deleted webhook, for example) is written to
#          STATE_DIR/discord_errors.log and not retried. The webhook URL is
#          never written to either place. A post now gives up after 15
#          seconds; it had no limit before. --test says what Discord
#          answered instead of always asking you to check the channel.
#          Email is a separate channel and is not queued.
#          (2) One failed listoracle call sent a red "Oracle Not Running"
#          card at once, even if the next pass was fine. It now takes
#          ORACLE_FAIL_PASSES failed 5-minute passes in a row (default 2,
#          1 = at once as before, 0 = never). The card quotes the error
#          digibyte-cli gave, and the call gives up after 60 seconds
#          instead of 15 minutes.
#   v2.11.4 — An alert when the node is running but not answering.
#          On 2026-12-30 my VPS host force-restarted the box and my mainnet
#          daemon took 15 minutes to load. The oracle was dark the whole
#          time and this monitor said nothing. Two causes:
#          (1) When every RPC failed, check_digidollar_active could not
#          read the deployment and reported it as not active, so the
#          oracle, price and quorum checks took their pre-activation path
#          ("standby") and stayed quiet. A daemon stuck loading, or one
#          that never came back, looked the same as one waiting for BIP9.
#          Check 1 now has a second half, check_rpc: is the node answering?
#          After RPC_FAIL_PASSES failed 5-minute passes in a row (default
#          3) one red "Node Not Answering" card goes out with the error
#          digibyte-cli gave, and one green card when it answers again. A
#          normal restart (7 to 8 minutes on my box in December 2026)
#          stays under 3 passes. 0 turns the alert off. While the node is
#          not answering, the checks that need RPC are skipped instead of
#          printing "standby"; disk, debug.log, memory, swap and NTP run.
#          (2) On a box running two daemons, auto-detect looks for a
#          process named digibyted and is satisfied by EITHER node, so
#          the mainnet instance reported my testnet daemon as its own and
#          could not see mainnet die. check_rpc now catches that case with
#          no config change. For an immediate Node Down card, set
#          DAEMON_PROCESS to that instance's own binary name. Linux keeps
#          only the first 15 characters of a process name, so the full
#          name (digibyted-mainnet) never matched; it is now cut to 15
#          before the lookup and either form works. The Node Down card
#          names the process it looked for.
#   v2.11.3 — The outbound peer alert fires only when an old version is
#          actually there. Check 14 compared the number of current
#          outbound peers with PEER_MIN_COMPAT_OUT (default 4) and nothing
#          else, so a node with too FEW outbound peers, every one of them
#          current, got "Outbound peers below v9.26.6" reading "Only 3 of 3
#          outbound peers report v9.26.6 or newer". My testnet26 node did
#          that three times in one afternoon on 2026-12-06, a warning and a
#          recovery each time, on Discord and by email. It held three
#          outbound peers that had not moved in three weeks plus a fourth
#          slot that kept changing hands: testnet26 has no working DNS seed
#          right now (DigiByte-Core/digibyte#462), so the address book
#          cannot refill. The pool was thin, not old.
#          The threshold is now capped at the outbound peers the node
#          actually has, so the alert needs at least one counted outbound
#          peer that is not current: "1 of 3" with two below the minimum
#          still fires, "3 of 3" does not. Low Peers (MIN_PEERS) still
#          covers a node that is nearly cut off. No config change on any
#          chain; a testnet operator who lowered PEER_MIN_COMPAT_OUT can put
#          it back or leave it. If the alert is active at update time and
#          every outbound peer is current, the next two passes clear it
#          with one green card. --dry-run prints the cap when it applies:
#          "threshold 4 (capped at 3 outbound)".
#   v2.11.2 — A clearer info icon, and no secrets on a command line.
#          (1) Lines where nothing was judged start with 🔵 instead of
#          ℹ️. In an email summary ℹ️ is hard to tell from ✅ at a
#          glance (Bob, @vicos59, #digidollar, 2026-11-03). Same meaning:
#          a list, a check turned off in config, a field the daemon does
#          not report, or a reading not confirmed yet. 🔵 is double-width
#          like ✅, so it takes one space where ℹ️ took two (v2.6.1).
#          (2) The SMTP login and the Discord webhook URL no longer
#          reach curl as arguments, which other accounts on the box can
#          read with ps. curl blanks a --user value once it starts (seen
#          on curl 8.5), which still leaves a short window, and it never
#          hides a URL, so the webhook was readable for the whole send.
#          Both now reach curl as a config line on stdin (curl -K -),
#          written by the printf builtin, so they sit on no command line
#          and never touch the disk.
#          (3) --test-email: after a successful send it points to the
#          README section on mail that lands in spam or never arrives.
#          (4) DD economy: the routine start-of-epoch wait reads 🔵, not
#          ⚠️. When a new 40-block oracle epoch starts, no node can price
#          the next block until that epoch's 7 signers finish, so the
#          daemon reports minting_restricted_reason health_state_not_ready
#          for a minute or two (7 blocks, about 2 minutes, measured on
#          mainnet 2026-11-06), and a summary landing in that window turned
#          the whole card yellow (first seen 2026-11-05 23:05 UTC). The
#          line is now 🔵 "minting paused: waiting for this epoch's signed
#          oracle price, block N of 40" and counts no warning when both
#          hold: the node's own detail (next_block_health.data_error) is
#          the epoch mismatch or no-quote text, and the MuSig2 round for
#          that epoch has not completed. Any other detail (a restart or
#          restore message), or a round that completed or failed and
#          still left the node without a quote, stays ⚠️, now with the
#          node's detail printed. The round state is the one
#          check_digidollar_active already reads, so no extra RPC.
#   v2.11.1 — The health summary reads green when the network is healthy.
#          v2.11.0 added three blue info lines for the peer census, and a
#          card that is always half blue teaches the reader to ignore
#          blue. Blue now means only "nothing was judged".
#          (1) Peer census line rewritten as one check line:
#          "Peers on v9.26.6+: 16 of 20 outbound, 13 of 19 inbound, plus
#          2 wallets". Outbound counts every outbound connection the alert
#          watches; inbound counts DigiByte nodes only, with wallets and
#          other clients listed after. ✅ when it passes, ⚠️ while the
#          alert is latched, ℹ️ when nothing was judged ("alert off in
#          config", no outbound yet, or below the threshold but not yet
#          confirmed). Wallet-tagged clients are now told apart from
#          "other" (seeders, crawlers, odd strings). All labels are what
#          peers report about themselves.
#          (2) The per-version list became one readable info line,
#          "Peer versions: v9.26.4 (1) · v9.26.5 (9) · v9.26.6 (3) ·
#          v9.26.7 (26)": nodes only, oldest to newest, the
#          PEER_VERSION_MAX versions with the most peers (default 6, 0 =
#          all, ties go to the newer version) plus "+N more (M peers)".
#          PEER_VERSION_DETAIL="no" hides it. --dry-run prints everything.
#          (3) MuSig2: the normal phases nonces_complete and signing are ✅
#          like complete. During nonces_complete the nonce count covers
#          the whole roster before the signer set is chosen, so it now
#          prints as a raw count ("34 nonces in") instead of a misleading
#          "34/7". Unknown states stay ℹ️, a parse failure stays ⚠️.
#          (4) DD economy line carries the node's own verdict when the
#          daemon reports one (health_status, minting_restricted_reason,
#          DigiByte Core v9.26.7): ✅ healthy, ⚠️ (and one warning) for
#          anything else, printed in the node's own words. Older daemons
#          without those fields keep the plain ℹ️ line. Still summary only,
#          no 5-minute alert: it is a network-wide condition.
#          (5) Prices print with six decimals, so $0.00314 reads $0.003140.
#   v2.11.0 — Peer version census (Check 14), report only. Idea from
#          shenger in #digidollar. Reads getpeerinfo once per pass and
#          sorts peers into floor-relative tiers: current (at or above
#          the minimum, rc/pre included), below minimum (v9.26.x under
#          the floor), legacy (pre-v9.26 Core) and other (anything that
#          is not a /DigiByte: full-node string, e.g. wallets, seeders,
#          Satoshi clients). Outbound counts only full-relay,
#          block-relay-only and manual connections; feeler and
#          addr-fetch probes are skipped, and peers still in the
#          handshake (version 0 or empty subver) are counted apart.
#          The health summary gains two or three info lines under the
#          Peers line. The 5-minute pass raises one yellow alert when
#          outbound peers at or above the minimum drop below
#          PEER_MIN_COMPAT_OUT, with a symmetric debounce: the alert and
#          the recovery each need PEER_DEBOUNCE_PASSES consecutive
#          passes, because a restart rebuilds outbound over minutes.
#          Inbound is reported, never alerted on. The minimum comes from
#          PEER_MIN_VERSION, else the bot's MIN_ACCEPTED_VERSION, else
#          v9.26.6 (the Thaw Day minimum, mainnet block 24,490,000,
#          2026-11-02 UTC). Never disconnects and never bans: subver is
#          self-reported free text, and IP bans outlive upgrades.
#   v2.10.1 — Hardening polish, no new features. (1) rotate_debuglog now
#          verifies the truncate step: if the safety copy landed but the
#          live file could not be truncated, a red "Rotation Incomplete"
#          card fires instead of a silent success. (2) check_memory and
#          check_chain gained numeric guards so a degenerate free/RPC
#          response becomes a warning line, not a bash arithmetic error.
#          (3) Emails now carry Date and Message-ID headers (RFC 5322
#          hygiene). (4) Comment parity with the ports: Check 8 and
#          Check 9 headers marked "(summary only)", STALE_PRICE_MINUTES
#          marked reserved.
#   v2.10.0 — Chain-vs-label mismatch warning (#43), plus an SPDX header
#          line and one corrected instruction.
#          (1) MISMATCH WARNING (#43). NETWORK_LABEL is free text that the
#          monitor took entirely on trust, so an operator whose CLI
#          resolved to the wrong daemon got a card titled "Mainnet Health
#          Summary" reporting testnet heights, quorum and prices, and
#          nothing errored. The only tell was the chain name already
#          printed on the Chain line, sitting beside a green checkmark
#          where nobody looks for a contradiction. check_chain now
#          compares the two and adds a SECOND line when they clearly
#          disagree, rather than recoloring the sync line: the node
#          really is synced, and "your label is wrong" is a different
#          claim that also has to hold when the node is BEHIND. No new
#          RPC and no new parse, both values were already in scope.
#          Counts as a warning and fires one yellow alert through
#          should_alert, which is a latch rather than a TTL, so a
#          persistent misconfiguration alerts ONCE instead of every 5
#          minutes and clears green when the config is fixed.
#          The comparison is deliberately ASYMMETRIC. The chain value is
#          a fixed enum (main/test/regtest/signet) so it is matched
#          EXACTLY, which is what keeps regtest from colliding with the
#          substring "test"; only the label is free text, so only the
#          label is matched loosely. A label must clearly NAME a chain to
#          be judged at all: the pattern needs "mainnet" or "testnet"
#          with an optional separator and a word boundary in front, so
#          "domain" and "Latest net" cannot fire. Silent on an empty
#          label, on a label naming neither chain, on a label naming
#          both, and on regtest, signet or an unknown chain. A false
#          warning here would be worse than the silence it replaces: it
#          would fire on correctly configured boxes and teach operators
#          to ignore the line. No config toggle by design, since the
#          check costs nothing at runtime and a label that names no chain
#          already opts out.
#          (2) DEBUG_LOG_ROTATE="no" NOTE CORRECTED, and the coexistence
#          rule documented. The Check 13 note named developer log capture
#          as the only reason rotation would be off and told the operator
#          to rotate by hand, which is wrong advice for anyone who turned
#          it off because logrotate owns the file. Raised by Aussie Epic
#          in the DigiDollar Gitter room; his own config then showed the
#          real hazard is CADENCE rather than tidiness. He had logrotate
#          at "size 2048M rotate 5" against this monitor's
#          DEBUG_LOG_MAX_MB default of 2048, the SAME threshold. The
#          monitor checks every 5 minutes and logrotate runs daily, so
#          the monitor reaches 2048 first nearly every time and
#          truncates to zero, and logrotate never sees a file big enough
#          to rotate. "rotate 5" never builds up: ONE generation on disk
#          while the operator believes there are five, with nothing
#          erroring and nothing warning. Same silent-misconfiguration
#          class as #42. The rule, now in all three templates and in
#          ORACLE_HARDENING_GUIDE.md: a 5-minute checker and a daily one
#          sharing a threshold is not belt-and-braces, because the
#          faster one RESETS the condition the slower one waits for.
#          Pick ONE owner of rotation. The debug.log.1 filename clash is
#          a consequence of sharing the job, not the headline.
#          (3) SPDX-License-Identifier: MIT added to the header block, so
#          the licence travels with any single-file copy.
#   v2.9.0 — Two changes, both on the health summary card.
#          (1) DD ECONOMY LINE (#40, requested in the DigiDollar Gitter
#          room). One info line under Price: "DD economy: $40,932.07 DD
#          minted, 40,461,618 DGB locked (332% collateralized)", identical
#          wording to the Gitter bot's FULL card so the two tools share a
#          vocabulary. Reads getdigidollarstats (total_dd_supply in CENTS,
#          total_collateral_dgb, health_percentage), field map verified on
#          v9.26.4 and v9.26.5 and cross-checked against nodes.bi-co.net.
#          Summary card only, never the 5-minute checks, so the RPC fires
#          twice a day per instance rather than 288 times. Information
#          only: no alert, no effect on the warning/issue totals, no
#          change to the card color. Silent-degrade on a missing RPC or a
#          field-map miss, DD_ACTIVE standby line pre-activation. New
#          DD_ECONOMY_ENABLED (default yes). Measured at 11ms and ~1-2
#          debug.log lines per call, so no interval gate needed. Idea
#          credit Bastian for the original bot-side line.
#          (2) NETWORK LABEL NOW LEADS THE SUMMARY TITLE (#41). Operators
#          reported they could not tell a Testnet26 card from a Mainnet
#          card in the same channel: two healthy cards opened with an
#          identical 24-character run and differed by one word mid-title.
#          Root cause was a v2.5.3 gap, send_discord and send_email both
#          prefix the label but send_summary built its title separately.
#          Title is now "Testnet26 Health Summary — ✅ All Systems
#          Healthy", matching every alert card and email subject, with
#          status at the tail where the embed border color already carries
#          it. Adds optional NETWORK_EMOJI (default empty, no change for
#          anyone who leaves it unset) which prefixes the label everywhere
#          via a single derived NETWORK_TAG, computed once at config load
#          so the emoji cannot double up on the email path.
#   v2.8.0 — Peer line now shows inbound/outbound split and the connection
#          cap: "Peers: 41 connected (34 in / 7 out, cap 125)". connections_in
#          is what serves wallets; near the cap a node starts bouncing them,
#          so this surfaces saturation at a glance for operators who would
#          never run the RPC by hand (JohnnyLawDGB/Bastian, Gitter). Reads
#          total from getnetworkinfo and maxconnections from the daemon conf,
#          both with graceful fallback — a missing RPC drops to the bare
#          getconnectioncount total, missing in/out fields drop the split,
#          an unreadable conf drops the cap. Display-only, no new alert; the
#          MIN_PEERS threshold is unchanged. Also: fixed "1 Warnings"/"1
#          Issues Detected" to singularize correctly; lowered the default
#          DIGIBYTE_UPDATE_TTL from 86400 to 21600 (a 24h TTL races a daily
#          summary schedule — the version check runs only in send_summary,
#          so the two periods collide; 6h is safely inside any cadence); and
#          reworded the getoracleprice log-volume note from a bare "~4,780
#          lines" to the mechanism behind it (one line per block across the
#          24h price window, ~5,760 blocks, so 4,780-5,800 by miss rate).
#   v2.7.1 — The debug.log alert now links straight to the guide. The v2.7.0
#            card ended with a bare filename ("ORACLE_HARDENING_GUIDE.md →
#            ...") that Discord and email clients won't linkify, so an
#            operator reading the alert on their phone had to go find the
#            repo by hand. It now carries the full anchor URL, landing them
#            on the exact section. Same fix on all three platforms; no
#            logic change, no new config.
#   v2.7.0 — The disk-safety release. Born from a real incident on my own
#            slot-17 VPS: testnet26's debug.log quietly reached 15 GB
#            before anything complained. Root cause chain, measured live
#            in July 2026: (a) enabling any debug category — and the old
#            oracle setup docs said debug=digidollar — silently disables
#            the daemon's automatic startup log-shrink (upstream
#            -shrinkdebugfile defaults to "on unless -debug is set");
#            (b) oracle boxes are exactly the machines that never
#            restart, so the one built-in bound never fires; (c) every
#            getoracleprice call with the category on writes one line per
#            block of the 24h price window (~5,760 blocks, so 4,780-5,800
#            by cache-miss rate) — a scan logging one line per miss — so
#            routine 5-minute monitoring
#            multiplies the growth ~374 MB/day measured with
#            digidollar+net vs ~8 MB/day default logging, same box.
#            Four features + one compatibility fix:
#            (1) DEBUG.LOG WATCHDOG (Check 13). Tracks debug.log size
#            and growth-per-day, and names any enabled debug categories
#            (via the `logging` RPC) right in the summary line and the
#            yellow alert — "disk is filling" becomes "here's why, and
#            the one-line fix". Config: DEBUG_LOG_WARN_MB (1024).
#            (2) SAFE AUTO-ROTATION — DEFAULT ON (behavior change!).
#            At DEBUG_LOG_MAX_MB (2048) the monitor copies debug.log to
#            debug.log.1 and truncates the live file in place (daemon
#            keeps writing; rm/mv would leak the space until restart).
#            Evidence rules: copy-first (truncate only if the copy
#            landed), nothing lost until a SECOND rotation overwrites
#            .1 (~4 GB of newest history always on disk at defaults),
#            every rotation posts a blue card (never silent), skipped
#            with a red card when free space can't hold the safety
#            copy, dry-run touches nothing. DEBUG_LOG_ROTATE="no" to
#            opt out when capturing logs for a developer.
#            (3) DISK USAGE WARNING BAND (closes #33). Yellow at
#            DISK_USED_PCT_WARN (80%) while MIN_DISK_GB stays the red
#            floor. My June→July disk crawl from 67%→72% produced zero
#            honest warnings — the only alert that fired was a
#            misconfigured threshold. Now the calm heads-up exists.
#            (4) PRICE_CHECK_EVERY (1). Run the getoracleprice
#            freshness check every Nth pass — the knob for small-VPS
#            operators to cut the loudest log source to 1/N without
#            losing daemon/disk/quorum detection. Default = every pass,
#            exactly the old behavior. Summaries always check.
#            (5) v9.26.5-READY (PR #429 by DigiSwarm). That release
#            buries the DigiDollar deployment (BIP90) and reshapes
#            getdigidollardeploymentinfo. The buried shape keeps
#            status/"active", and this release adds an explicit
#            fallback via {type:"buried", active:true} plus graceful
#            degradation notes on every field the quorum check reads —
#            upgrade daemon and monitor in either order.
#   v2.6.3 — Two operator-suggested additions.
#            (1) DIGIBYTE VERSION NOW UPDATE-AWARE (caught by Baumer). The
#            node-version line (Check 9) compares the running version
#            against the latest DigiByte Core release on GitHub
#            (releases/latest, cached daily per instance) and colours the
#            icon: ✅ green when running the latest release or newer, ℹ️
#            blue "— vX.Y.Z available" when a newer release is out. Falls
#            back to the plain ℹ️ line when GitHub is unreachable or the
#            check is disabled — never blocks a run, and never fetches or
#            writes its cache during --dry-run. Previously the line was
#            always blue regardless of whether an update existed. New
#            config: DIGIBYTE_UPDATE_CHECK ("yes"), DIGIBYTE_UPDATE_TTL
#            (86400). Uses releases/latest, which GitHub only points at a
#            real (non-prerelease) release, so operators are never nudged
#            toward an RC.
#            (2) SERVICE_NAME="none" ESCAPE HATCH (caught by Aussie Epic).
#            Operators who deliberately run headless WITHOUT systemd
#            (tmux/screen, Docker, runit, a hand-started -daemon) can set
#            SERVICE_NAME="none" (also "skip"/"disabled") to replace the
#            systemd check with an ℹ️ "check disabled" line instead of a 🔴
#            on a missing/idle unit. The daemon and oracle-process checks
#            still run — only the systemd unit lookup is suppressed.
#   v2.6.2 — Three operator-suggested fixes (two cosmetic, one alert-logic).
#            (1) VERSION LINE CLEANUP. check_version now strips the
#            bitcoin-legacy /Name:Version/ user-agent wrapper that
#            getnetworkinfo → .subversion returns. Line goes from
#            "ℹ️  /DigiByte:9.26.4/" to "ℹ️  DigiByte: v9.26.4" — the
#            slashes are meaningful to network peers but noise to
#            operators reading a health summary. Matches the format
#            oracle-network-status.sh has always used in the Gitter
#            Software section. Handles rc builds and hash suffixes
#            correctly (/DigiByte:9.26.0rc46/ → DigiByte: v9.26.0rc46).
#            (2) EMAIL TIME LINE IN UTC. Time: line in email body now
#            uses UTC ('date -u') instead of VPS-local timezone ('date').
#            Matches Discord/Slack card timestamp convention (both use
#            UTC internally, client renders to viewer-local). Operators
#            on VPS in different timezones than their home no longer
#            need to mentally convert CEST/PST/AEST — UTC is universal
#            reference. No config change; automatic.
#            (3) SWAP ALERT NOW PRESSURE-GATED (caught by Aussie Epic).
#            A filled swap is no longer treated as memory pressure on its
#            own. After a -reindex (or any heavy transient) the kernel can
#            page GBs out to swap and never page them back in; on a box
#            later upgraded from 16GB to 32GB RAM that left a permanent red
#            swap alert while RAM sat at 40% and nothing was stalling.
#            check_swap now only raises the yellow alert when there is
#            *current* pressure, judged by two independent signals (either
#            one fires): Linux PSI (/proc/pressure/memory "some avg10" >
#            PSI_SWAP_THRESHOLD) or RAM usage >= SWAP_MEM_HEADROOM_PCT.
#            A stale fill shows as an ℹ️ line ("stale — RAM 40%, PSI 0.00")
#            and no longer inflates the warning count. If neither signal
#            can be measured it fails safe and alerts as v2.4 did. New
#            config: SWAP_MEM_HEADROOM_PCT (default 70), PSI_SWAP_THRESHOLD
#            (default 5.0). Real pressure still alerts exactly as before.
#   v2.6.1 — Cosmetic fix (caught by Aussie Epic). ⚠️ (U+26A0 + VS16)
#            and ℹ️ (U+2139 + VS16) render as single-width text glyphs
#            in most terminals — the VS16 selector requests emoji
#            presentation but is honored inconsistently — while ✅ 🔴
#            💀 render as double-width emoji. Net effect in the health
#            summary: every ⚠️/ℹ️ line's label sat one column left of
#            the ✅/🔴 line labels, giving the summary a subtle-but-
#            persistent "some lines look squished" appearance. Every
#            ⚠️ and ℹ️ prefix now carries a second space so all
#            status lines line up at the same column regardless of the
#            terminal's emoji-width handling. Applies to DETAILS
#            summary lines, alert titles, and the top status header
#            ("⚠️  N Warnings"). One remaining single-space instance
#            in musig_detail (the "in progress" state added in v2.5.6)
#            is also brought in line. No logic change; no alert path
#            change — purely how the output renders. In Discord and
#            email the double-space is visually harmless (Discord
#            renders these as full-width emoji so the extra space
#            reads as intentional padding). Also: the update-available
#            footer URL now includes the https:// scheme —
#            "https://github.com/BaumerCrypto/digidollar-oracle-tools"
#            instead of the bare "github.com/..." — so email clients
#            auto-linkify it universally (Outlook desktop and some
#            corporate gateways only linkify URLs with an explicit
#            scheme). One-character change in build_footer; the Discord
#            embeds and terminal output benefit too.
#   v2.6.0 — Two features, one release.
#            (1) EMAIL NOTIFICATIONS (closes #17). New send_email() fires
#            on the same triggers as Discord — red/yellow/green state
#            changes plus the 12-hour summary — via curl's built-in SMTP
#            support (no mailx/postfix/sendmail needed; curl ships with
#            SMTP on every stock Ubuntu). Config-driven: EMAIL_ENABLED,
#            EMAIL_TO, SMTP_SERVER, SMTP_PORT, SMTP_USER, SMTP_PASS,
#            SMTP_FROM. Port 587 = STARTTLS (Gmail/Outlook default),
#            465 = implicit TLS. Gmail requires an App Password (2FA →
#            App passwords), never the account password. Subjects carry
#            severity ([ALERT]/[WARNING]/[RESOLVED]/[INFO]) and the
#            NETWORK_LABEL prefix (dual-instance parity with v2.5.3
#            Discord titles, applied at the send_email chokepoint). New
#            --test-email flag verifies SMTP settings with inline
#            diagnostics for the common failure modes. Backup channel
#            if Discord is down; primary channel for operators who
#            don't use Discord/Slack/Telegram.
#            (2) UPDATE CHECK. New check_for_update() fetches this
#            script's own published header from the GitHub main branch
#            (raw.githubusercontent.com — the same URL the repo's
#            publish-verification flow already trusts), extracts the
#            published SCRIPT_VERSION, and compares via sort -V. When a
#            newer version exists, every Discord card and email gains a
#            second footer line: "⬆️ vX.Y.Z available — <repo url>".
#            No new repo files — the version source IS the shipped
#            script header, so it can never drift from what operators
#            actually download. UPDATE_CHECK="yes" by default; silent
#            on every failure mode (no curl, timeout, offline, parse
#            failure → footer simply stays one line, monitor unaffected).
#            Result cached per-instance for UPDATE_CHECK_TTL seconds
#            (default 86400 = one GitHub fetch per day per instance).
#            Never fetches and never writes cache in --dry-run
#            (v2.5.4 dry-run-touches-nothing discipline).
#   v2.5.6 — Cosmetic fix. The MuSig2 summary line was emitted with a
#            three-space indent and no status icon, making it look
#            "broken" next to every other health line (which lead with
#            ✅/ℹ️/⚠️). It now carries its own status icon: ✅ when the
#            session is complete (matching what Discord+terminals show),
#            ℹ️  when a session is in progress (with the state name inline
#            so you still see it), ⚠️  when the session can't be parsed.
#            The redundant "✓" and parenthesized state suffix are dropped
#            since the icon now carries that meaning. No behavior change,
#            no alert path change — purely how the line renders.
#   v2.5.5 — Disk check enhancements (both suggested by Aussie Epic).
#            (1) The disk line now shows total size and used% next to
#            free space — "✅ Disk: 156GB free of 200GB (22% used)" —
#            using the total that df already returned but wasn't printed.
#            Falls back to the old free-only wording if the total can't
#            be parsed. (2) The Low Disk Space alert now names your
#            DigiByte datadir on its own line so you know exactly where
#            to clean up, via the new DATADIR config variable (default
#            $HOME/.digibyte). No RPC returns the datadir, so it's
#            config-declared — dual-instance operators set it PER CONFIG
#            (testnet: $HOME/.digibyte/testnet26, mainnet:
#            $HOME/.digibyte), same pattern as SERVICE_NAME and
#            NETWORK_LABEL, so each instance's alert names its own
#            datadir. The path appears only in the red alert, never the
#            green summary line.
#   v2.5.4 — Full-repo audit fixes (July 2026). (1) Default quorum bands
#            now actually 12/10 — the v2.5.1 changelog promised the tune
#            but this script kept 20/12 while both ports and all three
#            config templates already shipped 12/10. (2) Node Down alert
#            names the configured SERVICE_NAME instead of a hardcoded
#            digibyted.service (dual-instance operators were told to
#            check the wrong unit). (3) check_disk: new DISK_PATH config
#            knob for datadirs on non-/home mounts, plus a numeric guard
#            so a failed df reads "could not query" instead of a silent
#            green line. (4) --dry-run no longer deletes the legacy v2.0
#            quorum state files (dry-run must touch nothing). (5) Discord
#            payloads built with jq -n — a quote or backslash in
#            RPC-derived text could previously break the webhook POST
#            silently. (6) check_ntp degrades to a "could not verify"
#            warning on systems without timedatectl (containers) instead
#            of a false desync alert. (7) --test no longer double-labels
#            the card when NETWORK_LABEL is set.
#   v2.5.3 — send_discord() now prefixes every individual alert title with
#            NETWORK_LABEL (when set), not just the health summary and
#            --test alert. Fixes dual-instance operators (testnet+mainnet
#            on one VPS) getting an unlabeled "Node Down" card with no way
#            to tell which daemon fired it. Single chokepoint fix — every
#            alert_red/yellow/green/blue call routes through send_discord(),
#            so this covers all 19 individual alert types (Node Down,
#            Oracle Stopped, Chain Synced, Quorum Lost, Low Disk, etc.) at
#            once. No-op for single-instance operators without NETWORK_LABEL
#            set — zero behavior change for the common case. (caught by
#            digibyte-maxi during the v9.26.4 binary swap)
#   v2.5.2 — check_daemon() now auto-detects either digibyted (headless)
#            or digibyte-qt (GUI wallet). Sets DETECTED_DAEMON global so
#            downstream checks can branch. check_services() skips the
#            systemd check with an INFO line when the Qt wallet is running
#            outside systemd (no false red). Optional DAEMON_PROCESS
#            config override for anyone running both binaries on the same
#            box. Backports the $DAEMON_PROCESS parity that already
#            existed in the PowerShell version. (caught by Aussie Epic)
#   v2.5.1 — Add SCRIPT_VERSION constant + NETWORK_LABEL in Discord card
#            titles and dry-run/test output. Tune default quorum bands
#            from 20/12 → 12/10 (v2.0 defaults produced yellow alerts at
#            15/35 fresh — 2x the hard 7-of-35 floor — which conditioned
#            operators to ignore the check). Quorum counting stays on
#            heartbeat_status=="fresh" from v2.2.
#   v2.5 — DigiDollar BIP9 pre-activation guard. New
#          check_digidollar_active() sets DD_STATUS/DD_ACTIVE globals via
#          getdigidollardeploymentinfo, called first in both run_checks()
#          and send_summary() (--dry-run/--summary route through
#          send_summary, so the pre-flight must live in both).
#          check_oracle, check_price, check_services, check_quorum all
#          downgrade "no data" to standby INFO instead of red alert while
#          DD_ACTIVE=false. check_services now honours configurable
#          ${SERVICE_NAME:-digibyted.service}. check_version reads
#          $CLI getnetworkinfo → .subversion instead of the raw
#          `digibyted --version` (which pulled the wrong binary from
#          $PATH in dual-daemon setups).
#   v2.4 — Add swap pressure detection (Check #12). Fires a yellow
#          alert when swap usage exceeds SWAP_THRESHOLD_MB (default
#          100 MB). On a properly configured box with swappiness=10,
#          any meaningful swap usage signals real memory pressure —
#          the exact condition that silently killed daemons in the
#          PRE stale incident (June 2026). Companion to the OOM
#          protection added to the hardening guide in v1.3.
#          (fixes #26, suggested by shenger)
#   v2.3 — Add --config /path flag for dual-instance monitoring
#          (Issue #23 pattern from oracle-network-status.sh v1.4).
#          Two cron entries + two config files = independent testnet
#          and mainnet monitoring from one VPS. State files auto-
#          separate per config directory via dirname. Argument
#          parsing restructured: while loop replaces positional
#          case, handles --config + action flags in any order.
#   v2.2 — Switch quorum counting from last_price_usd (volatile —
#          resets during MuSig2 round transitions) to heartbeat_status
#          ("fresh" = online within 30 min). Matches the dashboard's
#          "Online Heartbeats" metric. Dramatically reduces false
#          alert volume during normal round cycling.
#   v2.1.1 — Fix: hysteresis now evaluates recovery band directly
#            against thresholds instead of cascading from prev_band
#            (22/35 from critical now lands on yellow, not green).
#            Default QUORUM_COOLDOWN raised 15→30 to match ~20-min
#            oracle oscillation cycle during testnet bootstrapping.
#   v2.1 — Anti-flap: cooldown timer + hysteresis buffer for quorum
#          alerts. Escalation (worse) fires immediately; recovery
#          (better) is throttled. Single quorum_state file replaces
#          three separate state files. Configurable via
#          QUORUM_COOLDOWN and QUORUM_HYSTERESIS in config.
#   v2.0 — Quorum margin tracking via getdigidollardeploymentinfo +
#          getoracles true. Configurable alert thresholds. MuSig2
#          session health in summary. (closes #6)
#   v1.5 — Replace dgb-oracle.service systemd check with listoracle
#          RPC (fixes Type=oneshot false positive, fixes #22)
#   v1.4 — RC44 warning/error differentiation per status enum
#          (active/warning/error) (fixes #21)
#   v1.3 — RC44 getoracleprice status enum fix (active not ok)
#   v1.2 — External config file, --dry-run flag, python3 → jq migration
#          (fixes #3, fixes #4, fixes #5)
#   v1.1 — Degraded consensus detection, NTP time sync check (fixes #1)
#   v1.0 — Initial release: 9 health checks, Discord webhooks, cron
#
###############################################################################

# ============================================================================
# DEPENDENCY CHECK
# ============================================================================

if ! command -v jq &>/dev/null; then
    echo "ERROR: jq is required but not installed. Run: sudo apt install jq"
    exit 1
fi

# ============================================================================
# ARGUMENT PARSING (before config loading — --config must be extracted first)
# ============================================================================

ACTION_FLAG=""
CONFIG_ARG=""

while [ $# -gt 0 ]; do
    case "$1" in
        --config)
            if [ -z "${2:-}" ] || [[ "${2:-}" == --* ]]; then
                echo "ERROR: --config requires a path argument."
                echo "Usage: $0 [--config /path] [--dry-run | --summary | --test | --test-email]"
                exit 1
            fi
            CONFIG_ARG="$2"
            shift 2
            ;;
        --dry-run|--summary|--test|--test-email)
            if [ -n "$ACTION_FLAG" ]; then
                echo "ERROR: Cannot combine $ACTION_FLAG and $1."
                echo "Usage: $0 [--config /path] [--dry-run | --summary | --test | --test-email]"
                exit 1
            fi
            ACTION_FLAG="$1"
            shift
            ;;
        *)
            echo "Usage: $0 [--config /path] [--dry-run | --summary | --test | --test-email]"
            exit 1
            ;;
    esac
done

# ============================================================================
# CONFIGURATION — DEFAULTS (override in ~/.oracle-monitor/config)
# ============================================================================

# Discord webhook URL — get this from your Discord server settings
# Server Settings > Integrations > Webhooks > New Webhook > Copy URL
DISCORD_WEBHOOK=""

# Email notifications (v2.6.0) — set EMAIL_ENABLED=true in the config to
# activate. Fires on the same triggers as Discord. Uses curl's built-in
# SMTP support (verify with: curl --version | grep smtp — standard on
# Ubuntu). See config.template for Gmail App Password setup.
EMAIL_ENABLED=false
EMAIL_TO=""           # Recipient address
SMTP_SERVER="smtp.gmail.com"
SMTP_PORT=587         # 587 = STARTTLS (Gmail/Outlook), 465 = implicit TLS
SMTP_USER=""          # SMTP login (usually your full email address)
SMTP_PASS=""          # Gmail: 16-char App Password — NOT your account password
SMTP_FROM=""          # "Display Name <you@example.com>" — empty = use SMTP_USER

# Update check (v2.6.0) — compares this script's version against the
# published copy on GitHub main once per UPDATE_CHECK_TTL seconds. When a
# newer version exists, Discord cards and emails gain a second footer
# line. Silent on any failure. Set UPDATE_CHECK="no" to disable.
UPDATE_CHECK="yes"
UPDATE_CHECK_URL="https://raw.githubusercontent.com/BaumerCrypto/digidollar-oracle-tools/main/oracle-monitor.sh"
UPDATE_CHECK_TTL=86400

# DigiByte Core version check (v2.6.3) — compares the running node's
# version against the latest DigiByte Core release on GitHub once per
# DIGIBYTE_UPDATE_TTL seconds. The node-version line in the health summary
# turns ✅ green when you're on the latest release (or newer) and stays
# 🔵 blue with a "vX.Y.Z available" note when a newer release exists.
# Silent on any failure (blue line, no note). Set to "no" to disable.
DIGIBYTE_UPDATE_CHECK="yes"
DIGIBYTE_UPDATE_TTL=21600

# DigiDollar economy line (v2.9.0, #40). Adds one info line under Price on
# the health summary showing network-wide DD minted, DGB locked, and the
# collateralization ratio, read from getdigidollarstats. Summary card only,
# never on the 5-minute checks, because a network-wide total under a
# "Node Down" card is noise at the exact moment you want signal.
# Information only: it never alerts, never counts toward the warning or
# issue totals, and never changes the card color. Silently omitted if the
# RPC is unavailable or its field names don't match, and it shows a standby
# line when DigiDollar isn't active on this chain. Set to "no" to skip the
# RPC call entirely.
DD_ECONOMY_ENABLED="yes"

# Peer version census (v2.11.0, Check 14). Report only: never disconnects,
# never bans. Reads getpeerinfo and adds peer version lines to the health
# summary. Set PEER_VERSION_CHECK="no" to skip the getpeerinfo call.
PEER_VERSION_CHECK="yes"
# Minimum version. Empty = use MIN_ACCEPTED_VERSION (the Gitter bot's key,
# often in the same config file), else the built-in v9.26.6. Resolved
# AFTER the config is sourced, so these defaults must stay empty.
PEER_MIN_VERSION=""
MIN_ACCEPTED_VERSION=""
# Alert when fewer than this many OUTBOUND peers report the minimum or
# newer and at least one outbound peer does not (v2.11.3: a node whose
# outbound peers are all current never alerts, however few it has).
# 0 = never alert (the summary lines still show).
PEER_MIN_COMPAT_OUT=4
# Consecutive 5-minute passes on the other side before the alert fires or
# recovers. 1 = no debounce.
PEER_DEBOUNCE_PASSES=2
# Blue "Peer versions" list on the health summary (v2.11.1). "no" hides it.
PEER_VERSION_DETAIL="yes"
# How many versions that list shows before "+N more (M peers)". The kept
# versions are the ones with the most peers, ties go to the newer version,
# shown oldest to newest. 0 = show every version.
PEER_VERSION_MAX=6

# Node answering (v2.11.4). The daemon process can be up while RPC is not:
# still loading after a restart, hung, or the process found belongs to the
# other node on a two-daemon box. After this many failed 5-minute passes in
# a row, one red card. A normal restart stays under 3. 0 = never alert.
RPC_FAIL_PASSES=3

# Oracle Not Running (v2.11.5). The node answers but listoracle fails.
# After this many failed 5-minute passes in a row, one red card. 1 = alert
# on the first miss (how it worked before v2.11.5). 0 = never alert.
ORACLE_FAIL_PASSES=2

# Optional glyph placed in front of NETWORK_LABEL on every alert title,
# email subject, and health summary header (v2.9.0, #41). Empty by default,
# so nothing changes for anyone who doesn't set it. Dual-instance operators
# can mark one instance so the two are distinguishable at a glance. The
# recommendation is to leave the production instance empty and flag the
# test one, e.g. NETWORK_EMOJI="🚧" in the testnet config. Has no effect
# unless NETWORK_LABEL is also set.
NETWORK_EMOJI=""

# Oracle settings
ORACLE_ID=0
ORACLE_NAME="my-oracle"
CLI="digibyte-cli -testnet"
WALLET_FLAG="-rpcwallet=oracle"

# Thresholds — basic health
MIN_PEERS=3
MIN_DISK_GB=5
STALE_PRICE_MINUTES=30  # Reserved for future use — staleness currently from RPC
MEM_THRESHOLD=90
SWAP_THRESHOLD_MB=100
# v2.6.2 — Swap "pressure" is only real when RAM is actually tight. A
# filled swap can be a stale leftover from a past -reindex/verify/backup
# that the kernel never paged back in (common after a RAM upgrade). These
# two thresholds gate the swap alert on genuine *current* pressure:
#   SWAP_MEM_HEADROOM_PCT — only alert when RAM usage is at/above this %.
#   PSI_SWAP_THRESHOLD    — Linux only. /proc/pressure/memory "some avg10"
#                           above this = real stalls happening now. Either
#                           signal firing raises the alert; if neither can
#                           be measured the monitor fails safe and alerts.
SWAP_MEM_HEADROOM_PCT=70
PSI_SWAP_THRESHOLD="5.0"
MAX_CHAIN_BEHIND=10

# Path whose filesystem is watched for free disk space (v2.5.4).
# Set this to the mount that holds your DigiByte datadir if it isn't
# under /home (e.g. DISK_PATH="/mnt/blockchain").
DISK_PATH="/home"

# DigiByte datadir named in the Low Disk Space alert (v2.5.5) so the
# operator knows exactly where to clean up. Display-only — the monitor
# never reads or deletes anything here. Dual-instance operators should
# set this per config file (see config.template) so each instance's
# alert names its own datadir.
DATADIR="$HOME/.digibyte"

# ---- v2.7.0: disk + debug.log safety net -----------------------------------

# Yellow disk band (closes #33). Fires a warning at this used-% while the
# MIN_DISK_GB red floor above stays the hard alarm. A 96 GB disk crosses
# 80% with ~19 GB still free — early enough to act calmly instead of at
# the cliff edge. Set to 0 to disable the band.
DISK_USED_PCT_WARN=80

# debug.log watchdog (Check 13). Yellow alert when the daemon's debug.log
# reaches this many MB. The alert names any enabled debug categories (via
# the local `logging` RPC) because enabling one — e.g. debug=digidollar
# from the old oracle setup docs — also disables the daemon's automatic
# startup log-shrink, and long-uptime oracle boxes then grow without
# bound (measured on my slot-17 VPS: ~374 MB/day with digidollar+net
# enabled vs ~8 MB/day with default logging).
DEBUG_LOG_WARN_MB=1024

# debug.log safe auto-rotation — DEFAULT ON (v2.7.0 behavior change).
# When debug.log reaches DEBUG_LOG_MAX_MB the monitor copies it to
# debug.log.1 and truncates the live file in place (the daemon keeps
# writing — no restart, no lost file handle). The previous .1 is only
# overwritten by the NEXT rotation, so ~2x DEBUG_LOG_MAX_MB of the newest
# history always survives for debugging. Every rotation posts a blue
# Discord card — never silent. Skipped (with a red card) if free space
# can't hold the safety copy. Set DEBUG_LOG_ROTATE="no" if you are
# actively capturing logs for a developer and must keep everything.
DEBUG_LOG_ROTATE="yes"
DEBUG_LOG_MAX_MB=2048
DEBUG_LOG_KEEP=1

# Run the getoracleprice freshness check (Check 5) on every Nth 5-minute
# pass. On a node with debug=digidollar enabled, every getoracleprice
# call writes roughly one line per block of the 24h price window (~5,760
# blocks; 4,780-5,800 by miss rate) — setting 3 here means one price
# check per 15 minutes, a third of that log volume, at the cost of up to
# 10 extra minutes' stale-price alert latency. 1 (default) = every pass,
# exactly the pre-2.7.0 behavior. Summaries and --dry-run always check.
PRICE_CHECK_EVERY=1

# Thresholds — quorum margin (v2.0)
# These define the alert bands for network-wide oracle liveness.
# Quorum threshold (oracle_consensus_required) comes from the chain via
# getdigidollardeploymentinfo — not hardcoded here.
#
# QUORUM_GREEN: at or above this count = comfortable, no alerts
# QUORUM_YELLOW: at or above this but below green = "getting thin" warning
# Below QUORUM_YELLOW but at/above consensus_required = red, at quorum edge
# Below consensus_required = CRITICAL — DD bundle signing may halt
#
# Defaults (tuned in v2.5.1, code fixed in v2.5.4): 12/10 for mainnet
# (35-slot roster, 7-of-35 quorum). The old 20/12 defaults produced
# yellow at 15/35 fresh — more than 2x the hard 7-of-35 floor — which
# conditioned operators to ignore the check. Override for testnet:
# GREEN=10, YELLOW=8.
QUORUM_GREEN=12
QUORUM_YELLOW=10

# Anti-flap — quorum alert throttling (v2.1)
# QUORUM_COOLDOWN: minimum minutes between quorum recovery alerts.
#   Escalation (getting worse) ALWAYS fires immediately regardless.
#   Only recovery (getting better) is throttled by this timer.
#   Set to 0 to disable cooldown (v2.0 behavior).
QUORUM_COOLDOWN=30

# QUORUM_HYSTERESIS: buffer above threshold required for recovery.
#   Prevents oscillation when the count hovers right at a boundary.
#   Example: GREEN=20, HYSTERESIS=3 → recovery to green needs 23+.
#   Set to 0 to disable hysteresis (v2.0 behavior).
QUORUM_HYSTERESIS=3

# ============================================================================
# LOAD EXTERNAL CONFIG (overrides defaults above)
# ============================================================================

# Determine config file path
if [ -n "$CONFIG_ARG" ]; then
    if [ ! -f "$CONFIG_ARG" ]; then
        echo "ERROR: Config file not found: $CONFIG_ARG"
        exit 1
    fi
    CONFIG_FILE="$CONFIG_ARG"
else
    CONFIG_FILE="${HOME}/.oracle-monitor/config"
fi

# Derive state directory from config file location
# (enables per-instance state when --config is used)
STATE_DIR=$(dirname "$CONFIG_FILE")

if [ -f "$CONFIG_FILE" ]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

mkdir -p "$STATE_DIR"

# v2.9.0 (#41): derive the display tag ONCE, here, right after the config
# is sourced. Every site that used to interpolate NETWORK_LABEL now reads
# NETWORK_TAG instead. Computing it in one place is what makes the emoji
# impossible to double up: send_summary deliberately hands send_email a
# tag-free subject because send_email prefixes at its own chokepoint, and
# applying the emoji separately in both would render it twice.
# Empty NETWORK_LABEL leaves NETWORK_TAG empty, so single-instance
# operators see no change at all.
NETWORK_TAG=""
if [ -n "${NETWORK_LABEL:-}" ]; then
    if [ -n "${NETWORK_EMOJI:-}" ]; then
        NETWORK_TAG="${NETWORK_EMOJI} ${NETWORK_LABEL}"
    else
        NETWORK_TAG="${NETWORK_LABEL}"
    fi
fi

# v2.11.0: resolve the peer census minimum once, after the config is
# sourced. Precedence: PEER_MIN_VERSION, then the bot's
# MIN_ACCEPTED_VERSION, then the built-in v9.26.6 (Thaw Day minimum).
# A value that does not parse as X.Y.Z falls through to the next source.
# rc/pre suffixes are dropped: the floor is a release number.
PEER_MIN_FLOOR=""
PEER_MIN_SOURCE=""
for _pmv_pair in "PEER_MIN_VERSION:${PEER_MIN_VERSION:-}" \
                 "MIN_ACCEPTED_VERSION:${MIN_ACCEPTED_VERSION:-}" \
                 "built-in:v9.26.6"; do
    _pmv_val="${_pmv_pair#*:}"
    if [[ "$_pmv_val" =~ ^v?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        PEER_MIN_FLOOR="v${BASH_REMATCH[1]}"
        PEER_MIN_SOURCE="${_pmv_pair%%:*}"
        break
    fi
done
unset _pmv_pair _pmv_val

# Runtime flag — set by --dry-run
DRY_RUN=false

# Runtime flag — set by send_summary (v2.11.0). The peer census debounce
# advances only on the 5-minute pass; summaries and dry-runs read it.
SUMMARY_MODE=false

# Runtime flag — set by check_rpc (v2.11.4).
RPC_OK=true

# ============================================================================
# UPDATE CHECK (v2.6.0)
# ============================================================================
# Fetches the published script header from GitHub main and compares
# SCRIPT_VERSION. The version source is the shipped file itself — no
# separate VERSION file to drift. Cached per instance (STATE_DIR) for
# UPDATE_CHECK_TTL seconds. Memoized per run. Every failure mode is
# silent: the footer just stays one line and the monitor is unaffected.
# Never called in --dry-run (callers sit below the dry-run early return),
# so dry-run never fetches and never writes the cache file.

UPDATE_AVAILABLE=""
UPDATE_CHECKED=false

check_for_update() {
    [ "$UPDATE_CHECKED" = true ] && return 0
    UPDATE_CHECKED=true
    [ "${UPDATE_CHECK:-yes}" = "yes" ] || return 0

    local cache_file="${STATE_DIR}/update_check_cache"
    local now cached_ts remote_ver=""
    now=$(date +%s)

    # Serve from cache while fresh (line 1 = epoch of last attempt,
    # line 2 = version found, empty on a failed fetch)
    if [ -f "$cache_file" ]; then
        cached_ts=$(sed -n '1p' "$cache_file" 2>/dev/null)
        if [[ "$cached_ts" =~ ^[0-9]+$ ]] && [ $((now - cached_ts)) -lt "${UPDATE_CHECK_TTL:-86400}" ]; then
            remote_ver=$(sed -n '2p' "$cache_file" 2>/dev/null)
        fi
    fi

    # Cache miss or expired — fetch the published header (5s cap so a
    # GitHub outage can't stall a cron run). Cache the attempt either
    # way: a failed fetch caches empty, which stays silent and defers
    # the retry to the next TTL window instead of hammering on failure.
    if [ ! -f "$cache_file" ] || ! [[ "${cached_ts:-}" =~ ^[0-9]+$ ]] || [ $((now - ${cached_ts:-0})) -ge "${UPDATE_CHECK_TTL:-86400}" ]; then
        remote_ver=$(curl -sf --max-time 5 "$UPDATE_CHECK_URL" 2>/dev/null \
            | grep -m1 '^readonly SCRIPT_VERSION=' \
            | cut -d'"' -f2)
        printf '%s\n%s\n' "$now" "$remote_ver" > "$cache_file" 2>/dev/null
    fi

    # Newer only: sort -V picks the highest; if that isn't what we're
    # running, an update exists. Running a dev version ahead of the
    # published one correctly stays silent.
    if [ -n "$remote_ver" ] && [ "$remote_ver" != "$SCRIPT_VERSION" ]; then
        local newest
        newest=$(printf '%s\n%s\n' "$SCRIPT_VERSION" "$remote_ver" | sort -V | tail -1)
        [ "$newest" = "$remote_ver" ] && UPDATE_AVAILABLE="$remote_ver"
    fi
}

# Footer for Discord cards and emails — one line normally, two when an
# update is available. Single chokepoint so every card and email agrees.
build_footer() {
    check_for_update
    local footer="Oracle Monitor v${SCRIPT_VERSION} — $ORACLE_NAME (ID $ORACLE_ID)"
    if [ -n "$UPDATE_AVAILABLE" ]; then
        footer="${footer}
⬆️ v${UPDATE_AVAILABLE} available — https://github.com/BaumerCrypto/digidollar-oracle-tools"
    fi
    printf '%s' "$footer"
}

# ============================================================================
# DIGIBYTE CORE VERSION CHECK (v2.6.3)
# ============================================================================
# Fetches the latest DigiByte Core release tag from the GitHub releases API
# and caches it per instance (STATE_DIR) for DIGIBYTE_UPDATE_TTL seconds.
# Same discipline as the self-update check above: memoized per run, silent
# on every failure (returns empty → check_version falls back to the plain
# 🔵 line), and — because check_version runs during --dry-run — it never
# fetches or writes the cache in dry-run (serves any stale cache read-only).
# Uses the releases/latest endpoint, which GitHub only points at a real
# (non-prerelease) release, so operators are never nudged toward an RC.

DIGIBYTE_LATEST=""
DIGIBYTE_CHECKED=false

get_latest_digibyte_release() {
    # Memoize per run
    if [ "$DIGIBYTE_CHECKED" = true ]; then
        printf '%s' "$DIGIBYTE_LATEST"
        return 0
    fi
    DIGIBYTE_CHECKED=true

    [ "${DIGIBYTE_UPDATE_CHECK:-yes}" = "yes" ] || return 0
    command -v curl >/dev/null 2>&1 || return 0

    local cache_file="${STATE_DIR}/digibyte_latest_cache"
    local ttl="${DIGIBYTE_UPDATE_TTL:-86400}"
    local now cached_ts
    now=$(date +%s)

    # Serve from cache while fresh (line 1 = epoch of last attempt,
    # line 2 = tag found, empty on a failed fetch)
    if [ -f "$cache_file" ]; then
        cached_ts=$(sed -n '1p' "$cache_file" 2>/dev/null)
        if [[ "$cached_ts" =~ ^[0-9]+$ ]] && [ $((now - cached_ts)) -lt "$ttl" ]; then
            DIGIBYTE_LATEST=$(sed -n '2p' "$cache_file" 2>/dev/null)
            printf '%s' "$DIGIBYTE_LATEST"
            return 0
        fi
    fi

    # v2.5.4 dry-run discipline: never fetch or write the cache in --dry-run.
    # Serve whatever (possibly stale) value the cache holds, read-only.
    if [ "${DRY_RUN:-false}" = true ]; then
        [ -f "$cache_file" ] && DIGIBYTE_LATEST=$(sed -n '2p' "$cache_file" 2>/dev/null)
        printf '%s' "$DIGIBYTE_LATEST"
        return 0
    fi

    # Cache miss or expired — fetch the latest release tag (8s cap so a
    # GitHub outage can't stall a cron run). Strip the leading "v" from the
    # tag ("v9.26.4" -> "9.26.4"). Cache the attempt either way: a failed
    # fetch caches empty, staying silent until the next TTL window.
    local latest
    latest=$(curl -sf --max-time 8 \
        -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/DigiByte-Core/digibyte/releases/latest" 2>/dev/null \
        | jq -r '.tag_name // empty' 2>/dev/null | sed 's/^v//')
    printf '%s\n%s\n' "$now" "$latest" > "$cache_file" 2>/dev/null

    DIGIBYTE_LATEST="$latest"
    printf '%s' "$DIGIBYTE_LATEST"
}

# ============================================================================
# NOTIFICATION FUNCTIONS — DISCORD + EMAIL
# ============================================================================

# ----------------------------------------------------------------------------
# Secrets stay off the command line (v2.11.2). Every account on the box can
# read a process's arguments (ps, /proc/<pid>/cmdline). curl blanks a --user
# value only after it has started, and never hides a URL, so the Discord
# webhook URL and the SMTP login reach curl as a config file on stdin
# (curl -K -) instead. The config line is written by printf, a shell
# builtin, so it has no command line of its own, and nothing touches disk.
# ----------------------------------------------------------------------------

# Quote a value for a curl config file: wrapped in double quotes, with
# backslash and double quote escaped (the only two characters that need it
# inside quotes). A plain character loop on purpose: the way
# ${var//pattern/replacement} treats backslashes in the replacement differs
# between bash 3.2 and 5.2.
curl_cfg_quote() {
    local raw="$1" out="" ch i
    for (( i = 0; i < ${#raw}; i++ )); do
        ch="${raw:i:1}"
        case "$ch" in
            \\|\") out="${out}\\${ch}" ;;
            *)     out="${out}${ch}" ;;
        esac
    done
    printf '"%s"' "$out"
}

# ----------------------------------------------------------------------------
# Discord delivery and the outbox (v2.11.5)
# should_alert marks an alert as sent before its card goes out, so a card
# that Discord never got used to be lost for good. A card that can't be
# delivered is now saved as a file in STATE_DIR/outbox and sent by a later
# 5-minute pass.
#   - One file per card. The name starts with the time it was written, so
#     name order is time order. The file holds the card, never the webhook.
#   - Only the 5-minute pass empties the outbox, as its very first step. A
#     --summary often starts in the same minute, and two runs emptying it
#     at once could post a card twice.
#   - If Discord takes a card but its answer never arrives, the card is
#     sent again. A card shown twice is better than one never shown.
# ----------------------------------------------------------------------------
OUTBOX_MAX_AGE=86400      # seconds a card is worth delivering (24 hours)
OUTBOX_MAX_CARDS=50       # most cards kept, the oldest go first
OUTBOX_PER_PASS=10        # most tries in one pass, so a pass stays short

DISCORD_CODE=""           # HTTP code of the last post, 000 = no answer
DISCORD_DOWN=false        # a post failed in this run, so don't wait again
DISCORD_NO_OUTBOX=false   # --test: report the result, never queue
OUTBOX_SEQ=0

# POST one JSON payload to the webhook. The payload (card text) stays an
# argument; the webhook URL arrives on stdin. Returns 0 = delivered,
# 1 = try again later (no answer, rate limited, Discord trouble),
# 2 = refused, trying again won't help.
discord_send() {
    DISCORD_CODE=$(printf 'url = %s\n' "$(curl_cfg_quote "$DISCORD_WEBHOOK")" \
        | curl -s -K - -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 15 \
            -H "Content-Type: application/json" -d "$1" 2>/dev/null)
    case "$DISCORD_CODE" in
        2??)            return 0 ;;
        429|5??|000|"") return 1 ;;
        *)              return 2 ;;
    esac
}

# One line per card that was given up on: when, why, which card.
discord_log() {
    local reason="$1" title log="$STATE_DIR/discord_errors.log"
    title=$(printf '%s' "$2" | jq -r '.embeds[0].title // "unknown card"' 2>/dev/null)
    printf '%s  not delivered (%s): %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')" \
        "$reason" "${title:-unknown card}" >> "$log" 2>/dev/null
    if [ "$(wc -l 2>/dev/null < "$log" || echo 0)" -gt 200 ]; then
        tail -n 100 "$log" > "$log.tmp" 2>/dev/null && mv -f "$log.tmp" "$log"
    fi
}

outbox_waiting() {
    local f
    for f in "$STATE_DIR/outbox"/*.json; do
        if [ -e "$f" ]; then return 0; fi
    done
    return 1
}

outbox_save() {
    local dir="$STATE_DIR/outbox" name cards extra i
    if ! mkdir -p "$dir" 2>/dev/null; then
        discord_log "could not create the outbox" "$1"
        return
    fi
    chmod 700 "$dir" 2>/dev/null
    while :; do
        OUTBOX_SEQ=$((OUTBOX_SEQ + 1))
        name=$(printf '%s-%s-%03d' "$(date +%s)" "$$" "$OUTBOX_SEQ")
        if [ ! -e "$dir/$name.json" ]; then break; fi
    done
    # Written under another name first, so no pass ever reads half a card.
    if ! { printf '%s' "$1" > "$dir/$name.tmp" && mv "$dir/$name.tmp" "$dir/$name.json"; } 2>/dev/null; then
        rm -f "$dir/$name.tmp"
        discord_log "could not write to the outbox" "$1"
        return
    fi
    cards=("$dir"/*.json)
    extra=$(( ${#cards[@]} - OUTBOX_MAX_CARDS ))
    for (( i = 0; i < extra; i++ )); do
        discord_log "outbox full" "$(cat "${cards[i]}" 2>/dev/null)"
        rm -f "${cards[i]}"
    done
}

# Deliver what is waiting, oldest first, and stop at the first failure.
outbox_flush() {
    if [ "$DRY_RUN" = true ] || [ -z "$DISCORD_WEBHOOK" ]; then return; fi
    local f written now tries=0
    now=$(date +%s)
    for f in "$STATE_DIR/outbox"/*.json; do
        if [ ! -e "$f" ]; then return; fi
        written="${f##*/}"
        written="${written%%-*}"
        if ! [[ "$written" =~ ^[0-9]+$ ]] || [ $((now - written)) -gt "$OUTBOX_MAX_AGE" ]; then
            discord_log "older than 24 hours" "$(cat "$f" 2>/dev/null)"
            rm -f "$f"
            continue
        fi
        if [ "$tries" -ge "$OUTBOX_PER_PASS" ]; then return; fi
        if [ "$tries" -gt 0 ]; then sleep 1; fi     # stay under the rate limit
        tries=$((tries + 1))
        discord_send "$(cat "$f")"
        case $? in
            0) rm -f "$f" ;;
            1) DISCORD_DOWN=true; return ;;
            *) discord_log "HTTP $DISCORD_CODE" "$(cat "$f")"; rm -f "$f" ;;
        esac
    done
}

# Post a card now, or queue it. An alert queues behind cards that are still
# waiting, so a recovery can't arrive before its alert. The health summary
# passes "now": it stands alone and doesn't have to wait its turn.
discord_post() {
    local payload="$1" when="${2:-}"
    if [ "$DISCORD_NO_OUTBOX" != true ]; then
        if [ "$DISCORD_DOWN" = true ] || { [ "$when" != now ] && outbox_waiting; }; then
            outbox_save "$payload"
            return
        fi
    fi
    discord_send "$payload"
    case $? in
        0) return ;;
        1) DISCORD_DOWN=true
           if [ "$DISCORD_NO_OUTBOX" != true ]; then outbox_save "$payload"; fi ;;
        *) if [ "$DISCORD_NO_OUTBOX" != true ]; then discord_log "HTTP $DISCORD_CODE" "$payload"; fi ;;
    esac
}

send_discord() {
    local color="$1"    # red=16711680, green=65280, yellow=16776960, blue=3447003
    local title="$2"
    local message="$3"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    # v2.5.3: prefix every individual alert title with NETWORK_LABEL (if set)
    # so dual-instance operators (e.g. testnet + mainnet on one VPS) can tell
    # which daemon fired the alert from the Discord card title alone, without
    # opening it. Single chokepoint — every alert_red/yellow/green/blue call
    # routes through here, so this covers Node Down, Oracle Stopped, Chain
    # Synced, Quorum Lost, etc. in one place instead of patching each call
    # site. No-op for single-instance operators who haven't set NETWORK_LABEL.
    # v2.9.0 (#41): reads NETWORK_TAG, which is NETWORK_LABEL optionally
    # prefixed by NETWORK_EMOJI. Derived once at config load.
    if [ -n "${NETWORK_TAG:-}" ]; then
        title="${NETWORK_TAG} — ${title}"
    fi

    if [ "$DRY_RUN" = true ] || [ -z "$DISCORD_WEBHOOK" ]; then
        echo "[$(date)] ALERT: $title — $message"
        return
    fi

    # v2.5.4: payload built with jq -n so quotes/backslashes in
    # RPC-derived text can't silently break the webhook POST.
    # v2.6.0: footer via build_footer() — gains a second line when a
    # newer published version exists.
    local payload
    payload=$(jq -n \
        --arg title "$title" \
        --arg desc "$message" \
        --argjson color "$color" \
        --arg footer "$(build_footer)" \
        --arg ts "$timestamp" \
        '{embeds: [{title: $title, description: $desc, color: $color, footer: {text: $footer}, timestamp: $ts}]}')
    discord_post "$payload"
}

# ----------------------------------------------------------------------------
# send_email (v2.6.0, closes #17) — plain-text email via curl SMTP.
# Same triggers as Discord. No mailx/postfix/sendmail — curl ships with
# SMTP support on stock Ubuntu (verify: curl --version | grep smtp).
# Port 587 (default) = STARTTLS via --ssl-reqd; port 465 = smtps://.
# NETWORK_LABEL prefixes the subject at this single chokepoint, matching
# the v2.5.3 Discord title pattern, so dual-instance operators can tell
# which daemon fired the email from the subject line alone.
# ----------------------------------------------------------------------------

send_email() {
    local subject="$1"
    local body="$2"

    [ "${EMAIL_ENABLED}" = "true" ] || return 0

    # v2.5.3 parity: label the subject for dual-instance operators
    # v2.9.0 (#41): NETWORK_TAG carries the optional NETWORK_EMOJI too.
    # Callers must pass a tag-free subject; the prefix belongs here only.
    if [ -n "${NETWORK_TAG:-}" ]; then
        subject="${NETWORK_TAG} — ${subject}"
    fi

    if [ "$DRY_RUN" = true ]; then
        echo "[$(date)] EMAIL would send to ${EMAIL_TO:-<not set>}: $subject"
        return 0
    fi

    # Essential fields — silently skip if not configured (mirrors the
    # empty-DISCORD_WEBHOOK behavior; --test-email diagnoses loudly)
    if [ -z "$EMAIL_TO" ] || [ -z "$SMTP_USER" ] || [ -z "$SMTP_PASS" ]; then
        return 0
    fi

    # Resolve display From and bare envelope address for --mail-from.
    # Handles both "Display Name <addr>" and bare "addr" formats.
    local from_display="${SMTP_FROM:-Oracle Monitor <${SMTP_USER}>}"
    local from_addr="$from_display"
    if [[ "$from_addr" == *"<"*">"* ]]; then
        from_addr="${from_addr##*<}"
        from_addr="${from_addr%%>*}"
    fi

    # Port 465 = implicit TLS (smtps://); everything else = STARTTLS
    local smtp_url
    if [ "${SMTP_PORT:-587}" = "465" ]; then
        smtp_url="smtps://${SMTP_SERVER:-smtp.gmail.com}:465"
    else
        smtp_url="smtp://${SMTP_SERVER:-smtp.gmail.com}:${SMTP_PORT:-587}"
    fi

    # Body: alert text + timestamp + the same footer the Discord cards
    # carry (including the update line when one is available)
    local full_body
    full_body="${body}

Time: $(date -u '+%Y-%m-%d %H:%M:%S UTC')
$(build_footer)"

    # RFC 2822 message via temp file → curl --upload-file
    local tmpfile
    tmpfile=$(mktemp /tmp/oracle-alert-XXXXXX.eml 2>/dev/null) || return 1

    printf 'Date: %s\r\nMessage-ID: <om.%s.%s@%s>\r\nFrom: %s\r\nTo: %s\r\nSubject: %s\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\n%s\r\n' \
        "$(LC_ALL=C date '+%a, %d %b %Y %H:%M:%S %z')" "$(date +%s)" "$$" "${from_addr#*@}" \
        "$from_display" "$EMAIL_TO" "$subject" "$full_body" > "$tmpfile"

    local curl_opts=(
        --silent
        --url "$smtp_url"
        --mail-from "$from_addr"
        --mail-rcpt "$EMAIL_TO"
        --upload-file "$tmpfile"
        --max-time 30
    )
    [ "${SMTP_PORT:-587}" != "465" ] && curl_opts+=(--ssl-reqd)

    # v2.11.2: the login reaches curl on stdin (see curl_cfg_quote), never
    # as --user on the command line.
    printf 'user = %s\n' "$(curl_cfg_quote "${SMTP_USER}:${SMTP_PASS}")" \
        | curl -K - "${curl_opts[@]}" > /dev/null 2>&1
    local exit_code=$?
    rm -f "$tmpfile"
    return $exit_code
}

# v2.6.0: each wrapper fires both channels on the same event. Email
# subjects carry the severity so inbox scanning works without opening.
alert_red()    { send_discord 16711680 "$1" "$2"; send_email "[ALERT] $1" "$2"; }
alert_yellow() { send_discord 16776960 "$1" "$2"; send_email "[WARNING] $1" "$2"; }
alert_green()  { send_discord 65280    "$1" "$2"; send_email "[RESOLVED] $1" "$2"; }
alert_blue()   { send_discord 3447003  "$1" "$2"; send_email "[INFO] $1" "$2"; }

# Only alert once per issue until it clears
# In --dry-run mode: always returns "should alert" but does NOT touch state files
should_alert() {
    local key="$1"
    local state_file="$STATE_DIR/$key"
    if [ "$DRY_RUN" = true ]; then
        return 0  # always "should alert" in dry-run, don't touch state
    fi
    if [ -f "$state_file" ]; then
        return 1  # already alerted
    fi
    touch "$state_file"
    return 0
}

# In --dry-run mode: always returns "nothing was set" and does NOT touch state files
clear_alert() {
    local key="$1"
    local state_file="$STATE_DIR/$key"
    if [ "$DRY_RUN" = true ]; then
        return 1  # pretend nothing was set, don't touch state
    fi
    if [ -f "$state_file" ]; then
        rm "$state_file"
        return 0  # was set, now cleared = recovery
    fi
    return 1  # wasn't set
}

# ============================================================================
# HEALTH CHECKS
# ============================================================================

ISSUES=0
WARNINGS=0
DETAILS=""

# v2.11.1: prices print with six decimals. jq -r prints a JSON number as
# is, so a price of exactly 3140 micro-USD read "$0.00314" one line above
# a "$0.003157". Non-numeric input ("unknown") passes through untouched.
fmt_price() {
    local p="$1" out
    if [[ "$p" =~ ^[0-9]*\.?[0-9]+([eE][-+]?[0-9]+)?$ ]]; then
        out=$(LC_ALL=C printf '%.6f' "$p" 2>/dev/null) || out="$p"
        printf '%s' "$out"
    else
        printf '%s' "$p"
    fi
}

# --- Check 1: Is digibyted (or digibyte-qt) running? ---
# v2.5.2: Auto-detects either the headless daemon or the Qt GUI wallet.
# DAEMON_PROCESS can be set in config to force a specific match
# (e.g. DAEMON_PROCESS="digibyte-qt"). Default order: digibyted first,
# then digibyte-qt. Sets the DETECTED_DAEMON global so check_services()
# can branch — the Qt wallet typically runs outside systemd, so the
# systemd check is skipped with an INFO line when Qt is the daemon.
check_daemon() {
    local daemon_candidate

    if [ -n "${DAEMON_PROCESS:-}" ]; then
        # Explicit override from config
        # v2.11.4: Linux keeps 15 characters of a process name, so a longer
        # value (digibyted-mainnet) could never match. Cut it here.
        if pgrep -x "${DAEMON_PROCESS:0:15}" > /dev/null 2>&1; then
            DETECTED_DAEMON="$DAEMON_PROCESS"
        fi
    else
        # Auto-detect: headless daemon first, then Qt wallet
        for daemon_candidate in digibyted digibyte-qt; do
            if pgrep -x "$daemon_candidate" > /dev/null 2>&1; then
                DETECTED_DAEMON="$daemon_candidate"
                break
            fi
        done
    fi

    if [ -n "${DETECTED_DAEMON:-}" ]; then
        if clear_alert "daemon_down"; then
            alert_green "✅ Node Recovered" "$DETECTED_DAEMON is running again."
        fi
        DETAILS+="✅ Node: $DETECTED_DAEMON running\n"
    else
        if [ -n "${DAEMON_PROCESS:-}" ]; then
            # v2.11.4: name the process that was looked for
            if should_alert "daemon_down"; then
                alert_red "🔴 Node Down" "$DAEMON_PROCESS is not running! Check: \`sudo systemctl status ${SERVICE_NAME:-digibyted.service}\`."
            fi
            DETAILS+="🔴 Node: NOT RUNNING (checked $DAEMON_PROCESS)\n"
            ISSUES=$((ISSUES + 1))
            return 1  # skip remaining checks
        fi
        if should_alert "daemon_down"; then
            alert_red "🔴 Node Down" "Neither digibyted nor digibyte-qt is running! For headless: \`sudo systemctl status ${SERVICE_NAME:-digibyted.service}\`. For Qt: launch the wallet."
        fi
        DETAILS+="🔴 Node: NOT RUNNING (checked digibyted, digibyte-qt)\n"
        ISSUES=$((ISSUES + 1))
        return 1  # skip remaining checks
    fi
    return 0
}

# The useful line of what digibyte-cli printed when it failed (v2.11.5:
# moved out of check_rpc, check_oracle uses it too). It prints "error code:
# -28 / error message: / <text>" for an RPC error and one "error: ..." line
# when it cannot connect. Reduced to printable ASCII and a sane length.
cli_error_line() {
    printf '%s\n' "$1" | awk '
        /^error message:/ { want = 1; next }
        NF && want { print; found = 1; exit }
        NF && first == "" { first = $0 }
        END { if (!found) print first }' | LC_ALL=C tr -cd '[:print:]' | cut -c1-160
}

# --- Check 1, second half: is the node answering RPC? (v2.11.4) ---
# A daemon process proves very little. It can sit in "Loading block index"
# for minutes after a restart, it can hang, and on a box running two nodes
# the process check_daemon found may belong to the other one. In all three
# every RPC fails, and before v2.11.4 that was read as "DigiDollar not
# active yet": the oracle, price and quorum checks went to standby and
# nothing alerted.
#
# Sets RPC_OK and returns 1 when the node does not answer, so the callers
# skip the checks that need RPC. Costs no extra RPC on a healthy node:
# check_digidollar_active has already had an answer. Only when it had none
# is getblockcount tried, which every daemon has, so an older daemon
# without the DigiDollar RPCs still counts as answering.
#
# Only the 5-minute pass counts failures, posts cards and touches state.
# Summaries, dry-runs and watch mode read it.
check_rpc() {
    local streak_file="$STATE_DIR/rpc_fail_streak"
    local passes="${RPC_FAIL_PASSES:-3}"
    [[ "$passes" =~ ^[0-9]+$ ]] || passes=3
    local own_pass=false
    if [ "$SUMMARY_MODE" != true ] && [ "$DRY_RUN" != true ]; then own_pass=true; fi

    RPC_OK=true
    local out="" err=""
    if [ -z "${DD_DEPLOY_INFO:-}" ]; then
        # A warning on stderr beside a good answer is still an answer, so
        # look for a line that is only a number.
        out=$($CLI -rpcclienttimeout=60 getblockcount 2>&1)
        if ! printf '%s\n' "$out" | grep -qE '^[0-9]+$'; then RPC_OK=false; fi
    fi

    if [ "$RPC_OK" = true ]; then
        if [ "$own_pass" = true ]; then
            rm -f "$streak_file"
            if clear_alert "rpc_down"; then
                alert_green "✅ Node Answering Again" "$DETECTED_DAEMON is answering RPC again."
            fi
        fi
        return 0
    fi

    err=$(cli_error_line "$out")
    [ -n "$err" ] || err="no output from digibyte-cli"

    local k
    k=$(cat "$streak_file" 2>/dev/null)
    [[ "$k" =~ ^[0-9]+$ ]] || k=0
    if [ "$own_pass" = true ]; then
        k=$((k + 1))
        echo "$k" > "$streak_file"
        if [ "$passes" -gt 0 ] && [ "$k" -ge "$passes" ] && should_alert "rpc_down"; then
            local span="for $k checks in a row"
            if [ "$k" -eq 1 ]; then span="on this check"; fi
            alert_red "🔴 Node Not Answering" "$DETECTED_DAEMON is running but has not answered RPC ${span}, so this oracle may not be signing."$'\n'"Last error: ${err}"$'\n'"A long load after a restart clears by itself. Otherwise check the end of ${DATADIR%/}/debug.log."$'\n'"If this machine runs two nodes, the process found may be the other one: check this node's own service, and set DAEMON_PROCESS."
        fi
    fi

    if [ -f "$STATE_DIR/rpc_down" ]; then
        DETAILS+="🔴 RPC: node not answering, oracle status unknown (${err})\n"
        ISSUES=$((ISSUES + 1))
    else
        DETAILS+="⚠️  RPC: node not answering, oracle status unknown (${err})\n"
        WARNINGS=$((WARNINGS + 1))
    fi
    return 1
}

# --- Check 2: Is the oracle running and signing? ---
# v2.11.5: one missed answer is not an outage. The red card waits for
# ORACLE_FAIL_PASSES failed 5-minute passes in a row. Only that pass counts,
# posts and touches state (as in check_rpc): a --summary often starts in the
# same minute, and one bad moment would otherwise count twice.
check_oracle() {
    local streak_file="$STATE_DIR/oracle_fail_streak"
    local passes="${ORACLE_FAIL_PASSES:-2}"
    [[ "$passes" =~ ^[0-9]+$ ]] || passes=2
    local own_pass=false
    if [ "$SUMMARY_MODE" != true ] && [ "$DRY_RUN" != true ]; then own_pass=true; fi

    # stderr goes to a file, so a warning beside a good answer can't end up
    # in the JSON, and the card can say what went wrong.
    local oracle_info rc errfile err=""
    errfile=$(mktemp /tmp/oracle-cli-XXXXXX 2>/dev/null) || errfile=""
    oracle_info=$($CLI -rpcclienttimeout=60 $WALLET_FLAG listoracle 2>"${errfile:-/dev/null}")
    rc=$?
    if [ -n "$errfile" ]; then
        err=$(cat "$errfile" 2>/dev/null)
        rm -f "$errfile"
    fi

    if [ "$rc" -ne 0 ] || [ -z "$oracle_info" ]; then
        if [ "$DD_ACTIVE" = "false" ]; then
            if [ "$own_pass" = true ]; then rm -f "$streak_file"; fi
            DETAILS+="🔵 Oracle: standby (DigiDollar deployment: $DD_STATUS)\n"
            return
        fi
        err=$(cli_error_line "$err")
        err="${err#error: }"
        [ -n "$err" ] || err="no output from digibyte-cli"

        local k
        k=$(cat "$streak_file" 2>/dev/null)
        [[ "$k" =~ ^[0-9]+$ ]] || k=0
        if [ "$own_pass" = true ]; then
            k=$((k + 1))
            echo "$k" > "$streak_file"
            if [ "$passes" -gt 0 ] && [ "$k" -ge "$passes" ] && should_alert "oracle_down"; then
                local span="for $k checks in a row"
                if [ "$k" -eq 1 ]; then span="on this check"; fi
                alert_red "🔴 Oracle Not Running" "The node is answering, but listoracle returned no data ${span}. Oracle may need to be restarted."$'\n'"Last error: ${err}"
            fi
        fi

        if [ -f "$STATE_DIR/oracle_down" ]; then
            DETAILS+="🔴 Oracle: not responding (${err})\n"
            ISSUES=$((ISSUES + 1))
        else
            DETAILS+="⚠️  Oracle: not responding (${err})\n"
            WARNINGS=$((WARNINGS + 1))
        fi
        return
    fi
    if [ "$own_pass" = true ]; then rm -f "$streak_file"; fi

    # Check if oracle is running (jq returns "true"/"false")
    local running
    running=$(echo "$oracle_info" | jq -r '.running // false' 2>/dev/null)

    if [ "$running" != "true" ]; then
        if should_alert "oracle_stopped"; then
            alert_red "🔴 Oracle Stopped" "Oracle ID $ORACLE_ID is loaded but not running. Check \`startoracle\`."
        fi
        DETAILS+="🔴 Oracle: stopped\n"
        ISSUES=$((ISSUES + 1))
    else
        if clear_alert "oracle_stopped"; then
            alert_green "✅ Oracle Recovered" "Oracle ID $ORACLE_ID is running and signing again."
        fi
        if clear_alert "oracle_down"; then
            alert_green "✅ Oracle Recovered" "Oracle ID $ORACLE_ID is responding again."
        fi

        # Get the price being reported
        local price
        price=$(echo "$oracle_info" | jq -r '.price_usd // "unknown"' 2>/dev/null)
        price=$(fmt_price "$price")
        DETAILS+="✅ Oracle: running — reporting \$$price\n"
    fi
}

# --- Check 3: Chain sync status ---
# --- v2.10.0 (#43): does the label agree with the chain the node reports? ---
# NETWORK_LABEL is free text the monitor otherwise takes entirely on trust.
# When CLI resolves to the wrong daemon the whole card is titled for one
# chain and populated from another, and nothing errors.
#
# The comparison is ASYMMETRIC on purpose:
#   - $chain is a fixed enum from getblockchaininfo (main/test/regtest/
#     signet), so it is compared EXACTLY. regtest therefore never collides
#     with the substring "test", by construction rather than by special case.
#   - NETWORK_LABEL is free text, so it is matched loosely, but it must
#     clearly NAME a chain before any judgement is made.
#
# The leading word boundary is what stops "Primary domain oracle" and
# "Latest net" from firing, and the absence of a trailing boundary is what
# lets "Testnet26" still match. Silent on an empty label, a label naming
# neither chain, a label naming both, and any chain value other than
# main or test. A false warning here would be worse than the silence it
# replaces, because it would fire on correctly configured boxes.
check_label_vs_chain() {
    local chain="$1"
    local mismatch=0

    if [ -n "${NETWORK_LABEL:-}" ]; then
        case "$chain" in
            main|test)
                local lbl says_main says_test
                lbl=$(printf '%s' "$NETWORK_LABEL" | tr '[:upper:]' '[:lower:]')
                # Patterns live in variables: the right-hand side of =~ must
                # not be quoted, and an inline literal would need escaping.
                local re_main='(^|[^a-z0-9])main[ _.-]?net'
                local re_test='(^|[^a-z0-9])test[ _.-]?net'
                says_main=0
                says_test=0
                if [[ "$lbl" =~ $re_main ]]; then says_main=1; fi
                if [[ "$lbl" =~ $re_test ]]; then says_test=1; fi
                # Names both, or names neither: intent is unknown, stay quiet.
                if [ $((says_main + says_test)) -eq 1 ]; then
                    if [ "$chain" = "test" ] && [ "$says_main" -eq 1 ]; then
                        mismatch=1
                    elif [ "$chain" = "main" ] && [ "$says_test" -eq 1 ]; then
                        mismatch=1
                    fi
                fi
                ;;
        esac
    fi

    # Every non-mismatch path clears, including the ones that returned early
    # for an empty or unjudgeable label. Leaving the latch set would suppress
    # a later real mismatch.
    if [ "$mismatch" -eq 0 ]; then
        if clear_alert "chain_label_mismatch"; then
            alert_green "✅ Chain/Label Mismatch Resolved" "NETWORK_LABEL and the chain this node reports ($chain) no longer disagree."
        fi
        return 0
    fi

    DETAILS+="⚠️  Label/chain mismatch: label \"$NETWORK_LABEL\", node reports ($chain). Check CLI in your config.\n"
    WARNINGS=$((WARNINGS + 1))
    if should_alert "chain_label_mismatch"; then
        alert_yellow "⚠️  Chain/Label Mismatch" "NETWORK_LABEL is \"$NETWORK_LABEL\" but this node reports chain ($chain)."$'\n'"Every other value on this card came from the ($chain) chain, so the block height, quorum and price are all from the wrong network."$'\n'"Fix the CLI line in your config. On a box running both chains, pin the chain explicitly on BOTH instances (see issue #42). Bare digibyte-cli reads the default conf, which may carry testnet=1."
    fi
    return 0
}

check_chain() {
    local chain_info
    chain_info=$($CLI getblockchaininfo 2>/dev/null)

    if [ $? -ne 0 ]; then
        DETAILS+="⚠️  Chain: could not query\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    local blocks headers chain
    blocks=$(echo "$chain_info" | jq -r '.blocks' 2>/dev/null)
    headers=$(echo "$chain_info" | jq -r '.headers' 2>/dev/null)
    chain=$(echo "$chain_info" | jq -r '.chain // "unknown"' 2>/dev/null)

    if ! [[ "$blocks" =~ ^[0-9]+$ ]] || ! [[ "$headers" =~ ^[0-9]+$ ]]; then
        DETAILS+="⚠️  Chain: could not parse height data\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    local behind=$((headers - blocks))

    if [ "$behind" -gt "$MAX_CHAIN_BEHIND" ]; then
        if should_alert "chain_behind"; then
            alert_yellow "⚠️  Chain Behind" "Node is $behind blocks behind (block $blocks / header $headers)."
        fi
        DETAILS+="⚠️  Chain: $behind blocks behind ($blocks / $headers)\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "chain_behind"; then
            alert_green "✅ Chain Synced" "Node is synced at block $blocks."
        fi
        DETAILS+="✅ Chain: synced at block $blocks ($chain)\n"
    fi

    # v2.10.0 (#43): runs on BOTH branches above, because a node can be
    # behind AND pointed at the wrong chain at the same time.
    check_label_vs_chain "$chain"
}

# --- Check 4: Peer count (v2.8.0: inbound/outbound split + cap) ---
# Total peer count still drives the MIN_PEERS threshold, unchanged. The
# display line is enriched with the inbound/outbound breakdown and the
# maxconnections cap so an operator can see saturation at a glance —
# connections_in is what serves wallets, and near the cap it starts
# bouncing them (JohnnyLawDGB, Gitter). Display-only: no new alert.
# Everything degrades gracefully — if getnetworkinfo is unavailable we
# fall back to the bare getconnectioncount total (pre-2.8.0 behavior);
# if the in/out fields are missing we show just the total; if the conf
# can't be read for maxconnections we show in/out without the cap.
check_peers() {
    # Rich source first: getnetworkinfo carries total + in + out in one call.
    local ni total cin cout peer_detail=""
    ni=$($CLI getnetworkinfo 2>/dev/null)
    if [ -n "$ni" ]; then
        read total cin cout < <(echo "$ni" | jq -r '"\(.connections) \(.connections_in) \(.connections_out)"' 2>/dev/null)
        # jq prints "null" for absent fields; treat those as unavailable.
        [ "$total" = "null" ] && total=""
        if [ -n "$cin" ] && [ "$cin" != "null" ]; then
            local maxc
            maxc=$(peer_maxconnections)
            peer_detail=" (${cin} in / ${cout} out, cap ${maxc})"
        fi
    fi

    # Fallback: getnetworkinfo failed or returned no usable total.
    if [ -z "$total" ]; then
        total=$($CLI getconnectioncount 2>/dev/null)
        peer_detail=""
        if [ -z "$total" ]; then
            DETAILS+="⚠️  Peers: could not query\n"
            WARNINGS=$((WARNINGS + 1))
            return
        fi
    fi

    if [ "$total" -lt "$MIN_PEERS" ]; then
        if should_alert "low_peers"; then
            alert_yellow "⚠️  Low Peers" "Only $total peers connected (minimum: $MIN_PEERS)."
        fi
        DETAILS+="⚠️  Peers: ${total} connected${peer_detail} (low!)\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "low_peers"; then
            alert_green "✅ Peers Recovered" "Peer count back to $total."
        fi
        DETAILS+="✅ Peers: ${total} connected${peer_detail}\n"
    fi
}

# Read maxconnections from the daemon's own config. Absent or commented
# means the operator is on the built-in default of 125 (inbound+outbound
# combined). DATADIR already points at the datadir for the debug.log
# watchdog, so digibyte.conf lives right there. Never fails loudly — any
# problem returns the documented default rather than a broken cap.
peer_maxconnections() {
    local conf="${DATADIR%/}/digibyte.conf" mc
    [ -f "$conf" ] || { echo "125"; return; }
    mc=$(grep -E '^[[:space:]]*maxconnections[[:space:]]*=' "$conf" 2>/dev/null | tail -1 | sed 's/.*=[[:space:]]*//;s/[[:space:]]*$//')
    if [ -n "$mc" ] && [ "$mc" -eq "$mc" ] 2>/dev/null; then echo "$mc"; else echo "125"; fi
}

# --- Check 14: Peer version census (v2.11.0, report only; card v2.11.1; alert rule v2.11.3) ---
# shenger asked in #digidollar (2026-11-01) for a peer minimum-version
# check. This is the report-only version: it NEVER calls disconnectnode
# or setban. subver is free text any peer can set, and an IP ban outlives
# the upgrade it was meant to force. The node's own consensus rules
# already decide which blocks it accepts. Every label below is what a
# peer reports about itself, not something the monitor can prove.
#
# Tiers are relative to the minimum (PEER_MIN_FLOOR), so the labels stay
# true when the next consensus change only moves the floor:
#   current        /DigiByte:X.Y.Z at or above the floor (rc/pre counted
#                  by base number; consensus-equivalent at the same base)
#   below minimum  v9.26.0 or newer, under the floor (DigiDollar-aware)
#   legacy         below v9.26.0 (pre-DigiDollar Core)
#   wallet         not a /DigiByte:X.Y.Z node string but names a wallet,
#                  e.g. "/digj:0.16.2/DigiByte Wallet:9.26/" (light client)
#   other          any other non-node string: seeders, crawlers, Satoshi
#                  clients, short or garbled strings
#   handshaking    version 0 or empty subver: counted apart, not tiered
# Version compare is a numeric array compare in jq, never sort -V.
#
# Outbound = connection_type outbound-full-relay, block-relay-only or
# manual. feeler and addr-fetch are short probes and are skipped. Older
# daemons without connection_type fall back to inbound==false.
#
# Health summary (v2.11.1), two lines under Peers:
#   ✅ Peers on v9.26.6+: 16 of 20 outbound, 13 of 19 inbound, plus 2 wallets
#   🔵 Peer versions: v9.26.4 (1) · v9.26.5 (9) · v9.26.6 (3) · v9.26.7 (26)
# Outbound counts every counted outbound connection, the same peers the
# alert watches. Inbound counts DigiByte nodes only; wallets and other
# clients follow as "plus N wallets, N other". The census line is a
# check: ✅ when it passes, ⚠️ while the alert is latched, 🔵 when nothing
# was judged (alert off in config, no outbound yet, or below the threshold
# but not yet confirmed by the debounce). The versions line is a list, not
# a check, so it is always 🔵: nodes in both directions, the
# PEER_VERSION_MAX versions with the most peers (ties go to the newer
# version), shown oldest to newest, then "+N more (M peers)". --dry-run
# prints the full breakdown whatever the settings.
#
# Alert: 5-minute pass only, outbound only (outbound peers are the node's
# own choice, which is where a partition would show). Fires when outbound
# current < PEER_MIN_COMPAT_OUT AND at least one counted outbound peer is
# not current. v2.11.3: the threshold is capped at the outbound total, so
# a thin pool where every outbound peer is current never fires.
# Symmetric debounce: the latch flips only after PEER_DEBOUNCE_PASSES
# consecutive passes on the other side, for the alert AND the recovery.
# No data (RPC failure, zero counted outbound) holds the state as is, so
# losing all outbound peers can't post a false recovery; Low Peers owns
# that case. Wallets cannot trip it: they are inbound-only light clients.
peer_census_tiers() {
    # $1 current $2 below $3 legacy $4 other $5 handshaking [$6 wallets]
    local out="$1 current"
    [ "$2" -gt 0 ] && out+=", $2 below minimum"
    [ "$3" -gt 0 ] && out+=", $3 legacy"
    [ "${6:-0}" -gt 0 ] && out+=", $6 wallets"
    [ "$4" -gt 0 ] && out+=", $4 other"
    [ "$5" -gt 0 ] && out+=", $5 handshaking"
    printf '%s' "$out"
}

check_peer_versions() {
    local latch="$STATE_DIR/peer_versions_low"
    local streak_file="$STATE_DIR/peer_versions_streak"

    case "${PEER_VERSION_CHECK:-yes}" in
        no|NO|No|false|off|0)
            # Disabled: no RPC call. Drop any stale latch so re-enabling
            # starts clean instead of carrying an old warning.
            if [ "$DRY_RUN" != true ]; then rm -f "$latch" "$streak_file"; fi
            return ;;
    esac

    local thr="${PEER_MIN_COMPAT_OUT:-4}"
    [[ "$thr" =~ ^[0-9]+$ ]] || thr=4
    local deb="${PEER_DEBOUNCE_PASSES:-2}"
    [[ "$deb" =~ ^[0-9]+$ ]] && [ "$deb" -ge 1 ] || deb=2
    local floor="${PEER_MIN_FLOOR:-v9.26.6}"
    local vmax="${PEER_VERSION_MAX:-6}"
    [[ "$vmax" =~ ^[0-9]+$ ]] || vmax=6

    local pi row
    pi=$($CLI getpeerinfo 2>/dev/null)
    if [ -n "$pi" ]; then
        row=$(echo "$pi" | jq -r --arg floor "$floor" --argjson vmax "$vmax" '
            def ver3: [scan("[0-9]+") | tonumber] | .[0:3];
            def vkey: ver3 + (if test("rc|pre")
                              then [0, ([scan("(?:rc|pre)([0-9]+)")] | if length > 0 then (.[0][0] | tonumber) else 0 end)]
                              else [1, 0] end);
            def vlist: map("v\(.t) (\(.n))") | join(" · ");
            ($floor | ver3) as $f
            | def role:
                if has("connection_type") then
                  if .connection_type == "inbound" then "in"
                  elif (.connection_type == "outbound-full-relay" or .connection_type == "block-relay-only"
                        or .connection_type == "manual") then "out"
                  else "skip" end
                elif .inbound == true then "in" else "out" end;
              def token:
                (.subver // "") as $s
                | if ($s | test("^/DigiByte:[0-9]+\\.[0-9]+\\.[0-9]+"))
                  then ($s | capture("^/DigiByte:(?<t>[^/(]+)").t) else null end;
              def tier($t; $s):
                if $t == null then (if ($s | test("wallet"; "i")) then "wallet" else "other" end)
                else ($t | ver3) as $v
                  | if $v >= $f then "current"
                    elif $v >= [9,26,0] then "below"
                    else "legacy" end
                end;
            [ .[]
              | role as $r
              | select($r != "skip")
              | (.subver // "") as $s
              | (if ($s == "") or (has("version") and .version == 0)
                 then {r: $r, c: "hs", t: null}
                 else token as $t | {r: $r, c: tier($t; $s), t: $t} end) ] as $p
            | def n($r; $c): [$p[] | select(.r == $r and .c == $c)] | length;
            ( [$p[] | select(.t != null) | .t] | group_by(.) | map({t: .[0], n: length}) ) as $g
            | ( $g | sort_by(-.n, (.t | vkey | map(-.))) ) as $ranked
            | ( if $vmax > 0 then $ranked[0:$vmax] else $ranked end ) as $kept
            | ( if $vmax > 0 then $ranked[$vmax:] else [] end ) as $hidden
            | [ n("out";"current"), n("out";"below"), n("out";"legacy"),
                (n("out";"other") + n("out";"wallet")), n("out";"hs"),
                n("in";"current"), n("in";"below"), n("in";"legacy"),
                n("in";"wallet"), n("in";"other"), n("in";"hs"),
                ($hidden | length), ($hidden | map(.n) | add // 0),
                ($kept | sort_by(.t | vkey) | vlist),
                ($g | sort_by(.t | vkey) | vlist) ]
            | @tsv' 2>/dev/null)
    fi

    if [ -z "$row" ]; then
        if [ "$SUMMARY_MODE" = true ]; then
            DETAILS+="🔵 Peers on ${floor}+: could not query getpeerinfo\n"
        fi
        return
    fi

    local oc ob ol oo oh ic ib il iw io ih hn hp vshow vall
    IFS=$'\t' read -r oc ob ol oo oh ic ib il iw io ih hn hp vshow vall <<< "$row"
    local out_total=$((oc + ob + ol + oo))
    local in_nodes=$((ic + ib + il))

    local latched=false
    [ -f "$latch" ] && latched=true

    # Evaluate the alert condition only when it is meaningful.
    # v2.11.3: the threshold is capped at the outbound peers the node
    # actually has, so the alert needs at least one counted outbound peer
    # that is not current. A thin pool where every outbound peer is current
    # (testnet26 at 3 of 3, 2026-12-06, no working DNS seed) is not a
    # version problem and stays quiet; Low Peers covers a node that is
    # nearly cut off.
    local eff_thr="$thr"
    if [ "$out_total" -lt "$eff_thr" ]; then eff_thr="$out_total"; fi
    local cond="hold"
    if [ "$thr" -eq 0 ]; then
        cond="off"
    elif [ "$out_total" -gt 0 ]; then
        if [ "$oc" -lt "$eff_thr" ]; then cond="low"; else cond="ok"; fi
    fi
    local cap_note=""
    if [ "$thr" -gt 0 ] && [ "$out_total" -gt 0 ] && [ "$eff_thr" -ne "$thr" ]; then
        cap_note=" (capped at ${eff_thr} outbound)"
    fi

    if [ "$SUMMARY_MODE" != true ] && [ "$DRY_RUN" != true ]; then
        if [ "$cond" = "off" ]; then
            rm -f "$latch" "$streak_file"
            latched=false
        elif [ "$cond" != "hold" ]; then
            local want=false
            [ "$cond" = "low" ] && want=true
            if [ "$want" = "$latched" ]; then
                rm -f "$streak_file"
            else
                local k
                k=$(cat "$streak_file" 2>/dev/null)
                [[ "$k" =~ ^[0-9]+$ ]] || k=0
                k=$((k + 1))
                if [ "$k" -ge "$deb" ]; then
                    rm -f "$streak_file"
                    if [ "$want" = true ]; then
                        touch "$latch"
                        latched=true
                        local rest=""
                        [ "$ob" -gt 0 ] && rest+=" $ob below minimum,"
                        [ "$ol" -gt 0 ] && rest+=" $ol legacy,"
                        [ "$oo" -gt 0 ] && rest+=" $oo other,"
                        rest="${rest%,}"
                        [ -n "$rest" ] && rest="${rest}."
                        alert_yellow "⚠️  Outbound peers below ${floor}" \
                            "Only ${oc} of ${out_total} outbound peers report ${floor} or newer (minimum: ${thr}).${rest}"$'\n'"Your node still validates on its own rules. This is a partition early warning, not a node fault."
                    else
                        rm -f "$latch"
                        latched=false
                        alert_green "✅ Outbound peers on ${floor}+ recovered" \
                            "${oc} of ${out_total} outbound peers on ${floor} or newer."
                    fi
                else
                    echo "$k" > "$streak_file"
                fi
            fi
        fi
    fi

    if [ "$DRY_RUN" = true ]; then
        local k
        k=$(cat "$streak_file" 2>/dev/null)
        [[ "$k" =~ ^[0-9]+$ ]] || k=0
        echo "[DRY RUN] Peer census: minimum ${floor} (source: ${PEER_MIN_SOURCE:-built-in}), outbound ${oc}/${out_total} current, threshold ${thr}${cap_note}, debounce ${deb}, latched=${latched}, streak=${k}, condition=${cond}"
        echo "[DRY RUN] Peer census detail: outbound $(peer_census_tiers "$oc" "$ob" "$ol" "$oo" "$oh"); inbound $(peer_census_tiers "$ic" "$ib" "$il" "$io" "$ih" "$iw")"
        echo "[DRY RUN] Peer versions (all, uncapped): ${vall:-none}"
    fi

    [ "$SUMMARY_MODE" = true ] || return

    # Census line: what is counted leads, so the numbers cannot be read as
    # oracles. "of" instead of a slash, and the wallet/other tail explains
    # why inbound nodes can be fewer than the Peers line's inbound total.
    local out_part in_part="" extras="" line
    if [ "$out_total" -gt 0 ]; then
        out_part="${oc} of ${out_total} outbound"
    else
        out_part="no outbound peers yet"
    fi
    [ "$in_nodes" -gt 0 ] && in_part=", ${ic} of ${in_nodes} inbound"
    if [ "$iw" -gt 0 ]; then
        extras="${iw} wallet"
        [ "$iw" -ne 1 ] && extras+="s"
    fi
    if [ "$io" -gt 0 ]; then
        [ -n "$extras" ] && extras+=", "
        extras+="${io} other"
    fi
    [ -n "$extras" ] && extras=", plus ${extras}"
    line="Peers on ${floor}+: ${out_part}${in_part}${extras}"

    if [ "$latched" = true ]; then
        DETAILS+="⚠️  ${line} (below ${thr}!)\n"
        WARNINGS=$((WARNINGS + 1))
    elif [ "$thr" -eq 0 ]; then
        DETAILS+="🔵 ${line} (alert off in config)\n"
    elif [ "$out_total" -eq 0 ]; then
        DETAILS+="🔵 ${line} (checking)\n"
    elif [ "$oc" -lt "$eff_thr" ]; then
        DETAILS+="🔵 ${line} (checking, below ${thr})\n"
    else
        DETAILS+="✅ ${line}\n"
    fi

    # Versions line: a list, not a check, so always 🔵.
    case "${PEER_VERSION_DETAIL:-yes}" in
        no|NO|No|false|off|0) ;;
        *)
            if [ -n "$vshow" ]; then
                local more=""
                if [[ "$hn" =~ ^[0-9]+$ ]] && [ "$hn" -gt 0 ]; then
                    local pw="peers"
                    [ "$hp" = "1" ] && pw="peer"
                    more=" · +${hn} more (${hp} ${pw})"
                fi
                DETAILS+="🔵 Peer versions: ${vshow}${more}\n"
            fi
            ;;
    esac
}

# --- Check 5: Oracle consensus price ---
# v1.1: Also detects degraded consensus (status != "ok" with price_usd=0)
# v1.3: RC44 - handle "active" status enum in consensus check (RC43 returned "ok", RC44 returns "active")
# v1.4: RC44 - differentiate warning (notice) from error (alert) per RC44 enum (active/warning/error)
# v1.5: Replace dgb-oracle.service systemd check with listoracle RPC (fixes Type=oneshot false positive, closes #22)
# See: https://github.com/BaumerCrypto/digidollar-oracle-tools/issues/1
check_price() {
    local price_info
    price_info=$($CLI getoracleprice 2>/dev/null)

    if [ $? -ne 0 ]; then
        if [ "$DD_ACTIVE" = "false" ]; then
            DETAILS+="🔵 Price: pending (DigiDollar deployment: $DD_STATUS)\n"
            return
        fi
        DETAILS+="⚠️  Price: could not query\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    local price_usd is_stale status oracle_count
    price_usd=$(echo "$price_info" | jq -r '.price_usd // "unknown"' 2>/dev/null)
    is_stale=$(echo "$price_info" | jq -r '.is_stale // false' 2>/dev/null)
    status=$(echo "$price_info" | jq -r '.status // "unknown"' 2>/dev/null)
    oracle_count=$(echo "$price_info" | jq -r '.oracle_count // 0' 2>/dev/null)
    price_usd=$(fmt_price "$price_usd")

    # Check 5a: Stale price (v1.0)
    if [ "$is_stale" = "true" ]; then
        if should_alert "stale_price"; then
            alert_yellow "⚠️  Stale Price" "Oracle consensus price is stale. Last price: \$$price_usd"
        fi
        DETAILS+="⚠️  Price: STALE — \$$price_usd\n"
        WARNINGS=$((WARNINGS + 1))
    # Check 5b: Error status — real problem, alert operator (v1.4)
    elif [ "$status" = "error" ]; then
        if should_alert "degraded_consensus"; then
            alert_yellow "⚠️  Degraded Consensus" "Network status: $status | Price: \$$price_usd | Oracles: $oracle_count. Network aggregation is failing."
        fi
        DETAILS+="⚠️  Price: \$$price_usd (status: $status, oracles: $oracle_count)\n"
        WARNINGS=$((WARNINGS + 1))
    # Check 5c: Warning status — network notice, no Discord alert (v1.4)
    elif [ "$status" = "warning" ]; then
        DETAILS+="⚠️  Price: \$$price_usd (status: $status, oracles: $oracle_count)\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "stale_price"; then
            alert_green "✅ Price Recovered" "Oracle price is fresh again: \$$price_usd"
        fi
        if clear_alert "degraded_consensus"; then
            alert_green "✅ Consensus Recovered" "Network consensus restored. Price: \$$price_usd"
        fi
        DETAILS+="✅ Price: \$$price_usd (fresh)\n"
    fi
}

# --- DD economy line (v2.9.0, #40; node verdict v2.11.1), summary only ---
#
# Requested in the DigiDollar Gitter room: show the network-wide DigiDollar
# economy on the monitor card the way oracle-network-status.sh has shown it
# on the Gitter card since bot v1.6.4. Identical wording between the two
# tools, so there is no new vocabulary for operators to learn.
#
# Called from send_summary() ONLY, never from run_checks(). The 5-minute
# runs post single-purpose alert cards ("Node Down", "Disk Filling Up")
# that carry no status block, so there is nowhere for this line to live
# there, and a network-wide total under a Node Down card would be noise at
# the exact moment the operator wants signal. Summary-only also keeps the
# RPC at two calls a day per instance instead of 288.
#
# This function never sends an alert card. v2.11.1: when the daemon
# reports its own verdict (health_status and minting_restricted_reason,
# seen on DigiByte Core v9.26.7 after Thaw Day) the line becomes a check:
# ✅ for "healthy" with no restriction, ⚠️ plus one warning for anything
# else, printed in the node's words so an unfamiliar value is shown rather
# than guessed at. The monitor sets no collateral threshold of its own. A
# daemon without those fields keeps the plain 🔵 information line.
# Worst case it appends nothing at all.
#
# COST (measured 2026-07-25, mainnet block 23,917,448, 129 open positions):
# 11 ms per call, and roughly 1-2 lines written to debug.log per call with
# debug=digidollar,net enabled. No interval gate needed, unlike
# getoracleprice which writes ~5,800 lines per call under the same
# settings (see PRICE_CHECK_EVERY).
#
# FIELD MAP (verified live on v9.26.4 testnet26 AND v9.26.5 mainnet,
# identical on both, so the BIP90 burial did not move these the way it
# moved .since in the two deployment RPCs):
#   total_dd_supply       cents, so 4093207 renders as $40,932.07
#   total_collateral_dgb  raw DGB with a long decimal tail, shown whole
#   health_percentage     collateralization ratio, integer percent
# Cross-checked against nodes.bi-co.net the same day: 40,932.07 DD /
# 40,461,618.46 DGB / 129 positions, matching this node exactly.
#
# Do NOT read oracle_price_cents from this RPC. It returns 0 while
# oracle_price_micro_usd carries the real value.
#
# Silent-degrade is the whole contract: a missing RPC, an error, a parse
# failure, or a field-map miss all omit the line rather than render
# something wrong or block the card.

# Thousands separator, pure bash, no external process. Deliberately not
# the sed loop the Gitter bot uses: sed label syntax differs subtly between
# GNU and BSD, and this runs identically on bash 3.2 (stock macOS) and
# bash 5, so the Linux and macOS ports share it byte for byte. Also avoids
# a fork per call. Input must already be an integer string.
group_thousands() {
    local n="$1" out=""
    while [ ${#n} -gt 3 ]; do
        out=",${n: -3}${out}"
        n="${n:0:${#n}-3}"
    done
    printf '%s%s' "$n" "$out"
}

# v2.11.2: is health_state_not_ready the routine start-of-epoch wait?
# Every 40 blocks a new oracle epoch starts, and no node can price the next
# block until that epoch's 7 signers finish and the bundle spreads. The
# daemon reports minting_restricted_reason health_state_not_ready for a
# minute or two (DigiByte Core v9.26.7: GetCandidateHealthQuote needs
# GetNextBlockOracleQuote, and ValidateMuSig2Bundle requires the bundle's
# epoch to equal the next block's epoch). Prints a short note when the
# restriction is that wait, and nothing when it is not.
#   (a) The node's own detail, next_block_health.data_error, must be the
#       epoch mismatch or the no-quote text. Anything else (restart,
#       restore, coins-view messages) is a real fault and stays a warning.
#   (b) The MuSig2 round for the next block's epoch must not have finished.
#       A round already "complete" (or "failed") that still leaves the node
#       without a quote is not the wait. The round state comes from the
#       getdigidollardeploymentinfo call check_digidollar_active made before
#       getdigidollarstats, so if the round completes between the two calls
#       the stats call sees the quote and the line is green; the older read
#       can only err toward a warning, never hide one. If the round state
#       cannot be read, (a) decides alone.
# The epoch length is 40 blocks on mainnet, testnet and regtest in v9.26.7
# (nDDOracleEpochBlocks). No RPC reports it.
DD_EPOCH_BLOCKS=40

dd_epoch_wait() {
    local stats="$1" err cand pos ce se st
    err=$(echo "$stats" | jq -r '.next_block_health.data_error // empty' 2>/dev/null)
    case "$err" in
        "v0x03 bundle epoch mismatch"*|"no valid oracle quote for the next block") ;;
        *) return 0 ;;
    esac
    cand=$(echo "$stats" | jq -r '.next_block_health.candidate_height // empty' 2>/dev/null)
    if ! [[ "$cand" =~ ^[0-9]+$ ]]; then
        printf '%s' "minting paused: waiting for this epoch's signed oracle price"
        return 0
    fi
    pos=$((cand % DD_EPOCH_BLOCKS))
    ce=$((cand / DD_EPOCH_BLOCKS))
    se=$(echo "${DD_DEPLOY_INFO:-}" | jq -r '.musig2_session.epoch // empty' 2>/dev/null)
    st=$(echo "${DD_DEPLOY_INFO:-}" | jq -r '.musig2_session.state // empty' 2>/dev/null)
    if [[ "$se" =~ ^[0-9]+$ ]] && [ -n "$st" ]; then
        [ "$se" -gt "$ce" ] && return 0
        if [ "$se" -eq "$ce" ]; then
            case "$st" in complete|failed) return 0 ;; esac
        fi
    fi
    printf '%s, block %s of %s' "minting paused: waiting for this epoch's signed oracle price" "$((pos + 1))" "$DD_EPOCH_BLOCKS"
}

check_dd_economy() {
    [ "${DD_ECONOMY_ENABLED:-yes}" = "yes" ] || return 0

    # Pre-activation chains have no economy to report. Matches the standby
    # wording the oracle, price, and quorum checks already use.
    if [ "$DD_ACTIVE" = "false" ]; then
        DETAILS+="🔵 DD economy: standby (DigiDollar deployment: $DD_STATUS)\n"
        return 0
    fi

    local stats
    stats=$($CLI getdigidollarstats 2>/dev/null) || return 0
    echo "$stats" | jq -e . >/dev/null 2>&1 || return 0

    local supply_cents collateral_dgb ratio
    supply_cents=$(echo "$stats" | jq -r '.total_dd_supply // empty' 2>/dev/null)
    collateral_dgb=$(echo "$stats" | jq -r '.total_collateral_dgb // empty' 2>/dev/null)
    ratio=$(echo "$stats" | jq -r '.health_percentage // empty' 2>/dev/null)

    # Field-map miss or a non-numeric value: omit the line entirely rather
    # than render a wrong number. This is the branch that fires if a future
    # release renames a field.
    [[ "$supply_cents" =~ ^[0-9]+$ ]] || return 0
    [[ "$collateral_dgb" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 0

    local supply_display locked_display ratio_display
    supply_display="$(group_thousands "$((supply_cents / 100))").$(printf '%02d' "$((supply_cents % 100))")"
    locked_display=$(group_thousands "${collateral_dgb%%.*}")

    # The ratio is a nice-to-have, not load-bearing. If it is missing or
    # non-numeric the line still renders without it.
    local pct=""
    if [[ "$ratio" =~ ^[0-9]+$ ]]; then
        pct="${ratio}% collateralized"
    fi
    local base="DD economy: \$${supply_display} DD minted, ${locked_display} DGB locked"

    # v2.11.1: the node's own verdict. Values are reduced to a safe
    # character set and length before they reach a card.
    local health_status restrict_reason
    health_status=$(echo "$stats" | jq -r '.health_status // empty' 2>/dev/null | tr -cd 'A-Za-z0-9_. -' | cut -c1-40)
    restrict_reason=$(echo "$stats" | jq -r '.minting_restricted_reason // empty' 2>/dev/null | tr -cd 'A-Za-z0-9_. -' | cut -c1-40)

    if [ -z "$health_status" ]; then
        ratio_display=""
        [ -n "$pct" ] && ratio_display=" (${pct})"
        DETAILS+="🔵 ${base}${ratio_display}\n"
        return 0
    fi

    local restricted=false note=""
    if [ -n "$restrict_reason" ] && [ "$restrict_reason" != "none" ]; then
        restricted=true
    fi
    [ -n "$pct" ] && note="${pct}, "
    if [ "$health_status" = "healthy" ] && [ "$restricted" = false ]; then
        DETAILS+="✅ ${base} (${note}healthy)\n"
        return 0
    fi
    # v2.11.2: the routine start-of-epoch wait is not judged (see dd_epoch_wait).
    if [ "$health_status" = "healthy" ] && [ "$restrict_reason" = "health_state_not_ready" ]; then
        local wait_note
        wait_note=$(dd_epoch_wait "$stats")
        if [ -n "$wait_note" ]; then
            DETAILS+="🔵 ${base} (${note}healthy, ${wait_note})\n"
            return 0
        fi
    fi
    if [ "$health_status" = "healthy" ]; then
        note+="healthy"
    else
        note+="health: ${health_status}"
    fi
    [ "$restricted" = true ] && note+=", minting restricted: ${restrict_reason}"
    # v2.11.2: print the node's own detail with a real restriction, reduced
    # to a safe character set and length like the other node values.
    if [ "$restricted" = true ]; then
        local detail
        detail=$(echo "$stats" | jq -r '(.next_block_health.data_error // "") as $n
            | if ($n | length) > 0 then $n else (.mint_volatility.data_error // "") end' 2>/dev/null \
            | tr -cd 'A-Za-z0-9_.:,=() -' | cut -c1-160)
        [ -n "$detail" ] && note+=", detail: ${detail}"
    fi
    DETAILS+="⚠️  ${base} (${note})\n"
    WARNINGS=$((WARNINGS + 1))
}

# --- Check 6: Disk space ---
# v2.5.4: Watches the filesystem holding DISK_PATH (default /home) so
# datadirs on other mounts can be monitored. Numeric guard: a failed df
# now reads as "could not query" instead of a silent green line.
check_disk() {
    local df_line avail_gb total_gb used_pct size_info
    df_line=$(df -BG "${DISK_PATH:-/home}" 2>/dev/null | tail -1)
    avail_gb=$(echo "$df_line" | awk '{print $4}' | tr -d 'G')
    total_gb=$(echo "$df_line" | awk '{print $2}' | tr -d 'G')

    if [ -z "$avail_gb" ] || ! [[ "$avail_gb" =~ ^[0-9]+$ ]]; then
        DETAILS+="⚠️  Disk: could not query ${DISK_PATH:-/home}\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    # v2.5.5: df column 2 is the filesystem total in 1G blocks — it was
    # always in the output, just never printed. Show it plus used% next
    # to free space. If the total is unparsable (nonstandard df), fall
    # back to the old free-only wording rather than showing garbage.
    size_info=""
    if [[ "$total_gb" =~ ^[0-9]+$ ]] && [ "$total_gb" -gt 0 ]; then
        used_pct=$(( (total_gb - avail_gb) * 100 / total_gb ))
        size_info=" of ${total_gb}GB (${used_pct}% used)"
    fi

    if [ "$avail_gb" -lt "$MIN_DISK_GB" ]; then
        if should_alert "low_disk"; then
            # v2.5.5: three-line alert with hard newlines — mobile Discord
            # clients soft-wrap unpredictably without explicit breaks. The
            # datadir sits on its own line as a clean copy target. Wording
            # is generic ("old logs or unused chain data") because this
            # alert fires on mainnet too, not just testnet.
            alert_red "🔴 Low Disk Space" "Only ${avail_gb}GB free${size_info}."$'\n'"Clean up old logs or unused chain data in:"$'\n'"${DATADIR%/}/"
        fi
        DETAILS+="🔴 Disk: ${avail_gb}GB free${size_info} (LOW!)\n"
        ISSUES=$((ISSUES + 1))
    # v2.7.0 (closes #33): yellow band well before the red floor. On my own
    # box the June→July crawl from 67%→72% used produced zero honest
    # warnings — the only alert that fired was a misconfigured threshold
    # doing accidental duty. The band gives the calm heads-up; the red
    # floor above stays the alarm. Only evaluated when df's total parsed
    # (used_pct exists) and the band is enabled (>0).
    elif [ -n "$size_info" ] && [[ "${DISK_USED_PCT_WARN:-80}" =~ ^[0-9]+$ ]] \
         && [ "${DISK_USED_PCT_WARN:-80}" -gt 0 ] && [ "$used_pct" -ge "${DISK_USED_PCT_WARN:-80}" ]; then
        if clear_alert "low_disk"; then
            alert_green "✅ Disk Space Recovered" "Disk space back to ${avail_gb}GB free${size_info}."
        fi
        if should_alert "disk_warn"; then
            alert_yellow "⚠️  Disk Filling Up" "${used_pct}% used — ${avail_gb}GB free${size_info}. The red alert fires below ${MIN_DISK_GB}GB free."$'\n'"The usual offender on an oracle box is a grown debug.log — check the debug.log line in your health summary."$'\n'"Datadir: ${DATADIR%/}/"
        fi
        DETAILS+="⚠️  Disk: ${avail_gb}GB free${size_info} — over ${DISK_USED_PCT_WARN:-80}% warn band\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "low_disk"; then
            alert_green "✅ Disk Space Recovered" "Disk space back to ${avail_gb}GB free${size_info}."
        fi
        if clear_alert "disk_warn"; then
            alert_green "✅ Disk Usage Back Under Band" "Disk usage back under ${DISK_USED_PCT_WARN:-80}% — ${avail_gb}GB free${size_info}."
        fi
        DETAILS+="✅ Disk: ${avail_gb}GB free${size_info}\n"
    fi
}

# --- Check 13: debug.log size + growth watchdog (v2.7.0) ---
# Why this check exists: DigiByte Core inherits Bitcoin Core's
# -shrinkdebugfile default of "on unless -debug is set". The moment an
# operator enables any debug category — and the oracle setup docs
# historically said debug=digidollar — automatic startup log-shrinking
# turns OFF. Oracle boxes are exactly the machines that never restart, so
# the one built-in bound never fires. Measured on my slot-17 VPS in July
# 2026: ~374 MB/day with digidollar+net enabled (testnet26) vs ~8 MB/day
# with default logging (mainnet) — same box, same monitor. The single
# biggest amplifier is getoracleprice, which writes one category-gated
# line per block of the 24h price window (~5,760 blocks; 4,780-5,800 by
# miss rate), so ordinary 5-minute monitoring multiplies the growth.
# This check makes the growth visible and names the cause;
# rotate_debuglog() below bounds it.
#
# Mechanics:
#   - Reads ${DATADIR}/debug.log size (missing file = quiet 🔵 line —
#     custom datadirs, fresh installs).
#   - Tracks growth-per-day via a rolling baseline in STATE_DIR (file:
#     debuglog_growth, "epoch bytes"; baseline advances at most hourly;
#     --dry-run reads it but never writes — v2.5.4 discipline).
#   - Calls the `logging` RPC (local, sub-millisecond, no chain scan) and
#     lists any enabled categories on the summary line and in the alert —
#     turning "disk is filling" into "here's why, and the one-line fix".
#   - Yellow at DEBUG_LOG_WARN_MB; green recovery when it drops back
#     under (usually via rotation, manual truncate, or category off +
#     daemon restart).
check_debuglog() {
    local log_path="${DATADIR%/}/debug.log"

    if [ ! -f "$log_path" ]; then
        DETAILS+="🔵 debug.log: not found at ${log_path} (custom datadir? set DATADIR in config)\n"
        return
    fi

    local size_bytes size_mb
    size_bytes=$(stat -c %s "$log_path" 2>/dev/null)
    [[ "$size_bytes" =~ ^[0-9]+$ ]] || size_bytes=$(wc -c < "$log_path" 2>/dev/null | tr -d ' ')
    if ! [[ "$size_bytes" =~ ^[0-9]+$ ]]; then
        DETAILS+="⚠️  debug.log: could not read size\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi
    size_mb=$(( size_bytes / 1048576 ))

    # Growth-per-day from a rolling baseline. Two different windows, on
    # purpose: the rate DISPLAYS once the baseline is >=1h old (a 5-minute
    # delta is noise), but the baseline only ADVANCES every 24h. Making
    # both 1h -- as the first cut of this did -- means the */5 cron resets
    # the baseline on the first pass past each hour mark, so 11 of every
    # 12 passes have <1h elapsed and print nothing: the rate would be
    # invisible ~92% of the time, including on most summaries and on the
    # yellow alert itself (caught on live cards before this ever shipped).
    # With a 24h advance the rate shows on ~96% of passes AND measures
    # growth over up to a full day, which is what a figure labelled
    # MB/day should mean. A rotation (size < baseline) resets it at once.
    local growth_file="$STATE_DIR/debuglog_growth" rate_note=""
    local now base_ts base_bytes elapsed
    now=$(date +%s)
    if [ -f "$growth_file" ]; then
        base_ts=$(awk '{print $1}' "$growth_file" 2>/dev/null)
        base_bytes=$(awk '{print $2}' "$growth_file" 2>/dev/null)
        if [[ "$base_ts" =~ ^[0-9]+$ ]] && [[ "$base_bytes" =~ ^[0-9]+$ ]]; then
            elapsed=$(( now - base_ts ))
            if [ "$elapsed" -ge 3600 ] && [ "$size_bytes" -ge "$base_bytes" ]; then
                rate_note=$(awk -v d=$(( size_bytes - base_bytes )) -v s="$elapsed" \
                    'BEGIN{printf " (+%.1f MB/day)", d/s*86400/1048576}')
            fi
        fi
    fi
    if [ "$DRY_RUN" != true ]; then
        if [ ! -f "$growth_file" ] || ! [[ "${base_ts:-}" =~ ^[0-9]+$ ]] \
           || [ $(( now - ${base_ts:-0} )) -ge 86400 ] \
           || [ "$size_bytes" -lt "${base_bytes:-0}" ]; then
            echo "$now $size_bytes" > "$growth_file"
        fi
    fi

    # Enabled debug categories — the attribution that makes the alert
    # actionable. `logging` is a local table lookup: safe every pass.
    local cats cats_suffix=""
    cats=$($CLI logging 2>/dev/null | jq -r '[to_entries[] | select(.value == true) | .key] | join(", ")' 2>/dev/null)
    [ -n "$cats" ] && [ "$cats" != "null" ] && cats_suffix=" — debug: ${cats}"

    if [ "$size_mb" -ge "${DEBUG_LOG_WARN_MB:-1024}" ]; then
        if should_alert "debuglog_large"; then
            local why fix
            if [ -n "$cats" ] && [ "$cats" != "null" ]; then
                why="Debug categories enabled: ${cats}. Any -debug category also disables the daemon's automatic startup log-shrink, so this file grows until rotated."
                fix="One-line fix if you're not actively debugging: remove the debug= line(s) from digibyte.conf, then restart the daemon at your next maintenance window."
            else
                why="No debug categories are enabled — this is default-logging growth (slow, but unbounded between restarts)."
                fix="The daemon truncates it automatically on the next restart (shrinkdebugfile default)."
            fi
            local rot_note
            if [ "${DEBUG_LOG_ROTATE:-yes}" = "yes" ]; then
                rot_note="Auto-rotation is ON: at ${DEBUG_LOG_MAX_MB:-2048}MB this monitor will copy to debug.log.1 and truncate in place — newest history preserved, blue card posted. If logrotate or another tool also rotates this file, only ONE should own it: see ORACLE_HARDENING_GUIDE.md."
            else
                rot_note="Auto-rotation is OFF (DEBUG_LOG_ROTATE=\"no\"). If logrotate or another tool owns this file, nothing to do here. Otherwise rotate manually: cp ${log_path} ${log_path}.1 && truncate -s 0 ${log_path}"
            fi
            alert_yellow "⚠️  debug.log Growing Large" "debug.log is ${size_mb}MB${rate_note}."$'\n'"${why}"$'\n'"${fix}"$'\n'"${rot_note}"$'\n'"Full guidance: https://github.com/BaumerCrypto/digidollar-oracle-tools/blob/main/ORACLE_HARDENING_GUIDE.md#debuglog-growth-rotation-and-the-disappearing-disk"
        fi
        DETAILS+="⚠️  debug.log: ${size_mb}MB${rate_note}${cats_suffix} (LARGE)\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "debuglog_large"; then
            alert_green "✅ debug.log Back Under Threshold" "debug.log is ${size_mb}MB — under the ${DEBUG_LOG_WARN_MB:-1024}MB warn threshold again."
        fi
        DETAILS+="✅ debug.log: ${size_mb}MB${rate_note}${cats_suffix}\n"
    fi
}

# --- debug.log safe auto-rotation (v2.7.0) — default ON ---
# Design rules, in priority order:
#   1. NEVER destroy the only copy of recent history. Rotation is
#      copy-then-truncate: cp debug.log → debug.log.1, then truncate the
#      LIVE file to zero in place. The daemon holds the file open — rm or
#      mv would leak the disk space until restart and orphan the write
#      handle; truncate -s 0 is the only safe primitive here. Nothing is
#      lost until a SECOND rotation overwrites debug.log.1 — at default
#      thresholds that keeps ~4 GB of the newest history on disk, which
#      is what a developer actually asks for in an incident.
#   2. NEVER rotate silently. Every rotation posts a blue card. Rotations
#      every few days are themselves the signal that a debug category
#      should probably come off (Check 13's line names it).
#   3. NEVER make things worse. The copy momentarily needs as much free
#      space as the log itself; below log-size + 512MB margin the
#      rotation is SKIPPED and a red card explains the manual path
#      (state-gated: fires once, not every 5 minutes).
#   4. If the copy fails, the live file is NOT touched (rule 1).
#   5. --dry-run prints what it would do and touches nothing.
# DEBUG_LOG_KEEP: rotated copies to retain (default 1 → debug.log.1).
# Values >1 shift .1→.2→… first. 0 is treated as 1 — truncate-without-
# copy is exactly the evidence destruction this design forbids.
rotate_debuglog() {
    [ "${DEBUG_LOG_ROTATE:-yes}" = "yes" ] || return 0
    local log_path="${DATADIR%/}/debug.log"
    [ -f "$log_path" ] || return 0

    local size_bytes size_mb
    size_bytes=$(stat -c %s "$log_path" 2>/dev/null)
    [[ "$size_bytes" =~ ^[0-9]+$ ]] || return 0
    size_mb=$(( size_bytes / 1048576 ))
    [ "$size_mb" -ge "${DEBUG_LOG_MAX_MB:-2048}" ] || return 0

    local keep="${DEBUG_LOG_KEEP:-1}"
    [[ "$keep" =~ ^[0-9]+$ ]] && [ "$keep" -ge 1 ] || keep=1

    if [ "$DRY_RUN" = true ]; then
        echo "[dry-run] debug.log is ${size_mb}MB ≥ DEBUG_LOG_MAX_MB=${DEBUG_LOG_MAX_MB:-2048}MB — would rotate (cp → ${log_path}.1, then truncate live file in place)."
        return 0
    fi

    # Rule 3 — free-space rail on the datadir's own filesystem.
    local avail_mb
    avail_mb=$(df -BM "$(dirname "$log_path")" 2>/dev/null | tail -1 | awk '{print $4}' | tr -d 'M')
    if ! [[ "$avail_mb" =~ ^[0-9]+$ ]] || [ "$avail_mb" -lt $(( size_mb + 512 )) ]; then
        if should_alert "debuglog_rotate_blocked"; then
            alert_red "🔴 debug.log Rotation Blocked" "debug.log is ${size_mb}MB (≥ ${DEBUG_LOG_MAX_MB:-2048}MB rotation threshold) but only ${avail_mb:-?}MB is free — the safety copy needs ~${size_mb}MB + 512MB margin."$'\n'"Free up space, then either wait for the next pass or rotate manually:"$'\n'"cp ${log_path} ${log_path}.1 && truncate -s 0 ${log_path}"
        fi
        return 1
    fi

    # KEEP>1: shift the retained chain (.1→.2, …) before the fresh copy.
    local i
    if [ "$keep" -gt 1 ]; then
        for (( i=keep-1; i>=1; i-- )); do
            [ -f "${log_path}.${i}" ] && mv -f "${log_path}.${i}" "${log_path}.$((i+1))" 2>/dev/null
        done
    fi

    # Rule 1/4 — copy first; truncate ONLY if the copy landed.
    if ! cp -f "$log_path" "${log_path}.1" 2>/dev/null; then
        if should_alert "debuglog_rotate_blocked"; then
            alert_red "🔴 debug.log Rotation Failed" "Could not copy ${log_path} to ${log_path}.1 — the live file was left untouched (evidence rule). Check permissions and free space."
        fi
        return 1
    fi
    if ! truncate -s 0 "$log_path" 2>/dev/null; then
        if should_alert "debuglog_rotate_blocked"; then
            alert_red "🔴 debug.log Rotation Incomplete" "The safety copy landed at ${log_path}.1 but the live file could not be truncated, so both copies are now on disk. Check permissions and attributes on ${log_path}."
        fi
        return 1
    fi

    clear_alert "debuglog_rotate_blocked" > /dev/null 2>&1
    clear_alert "debuglog_large" > /dev/null 2>&1

    # Rule 2 — every rotation is announced, never state-gated.
    alert_blue "🔁 debug.log Rotated" "debug.log reached ${size_mb}MB (rotation threshold: ${DEBUG_LOG_MAX_MB:-2048}MB)."$'\n'"Newest history preserved in: ${log_path}.1"$'\n'"Live file truncated in place — the daemon keeps writing, no restart needed. Nothing is lost until the NEXT rotation overwrites debug.log.1."$'\n'"Seeing this card often? A debug category is on — check the debug.log line in your health summary."
    return 0
}

# --- Price-check interval gate (v2.7.0) ---
# getoracleprice is the single loudest RPC a v9.26.4 node exposes when
# debug=digidollar is enabled (one line per block of the 24h price
# window — ~5,760 blocks, 4,780-5,800 by miss rate). PRICE_CHECK_EVERY=N
# runs Check 5 on every Nth pass instead of all of them. N=3 with the
# stock */5 cron = one price check per 15 minutes — a third of that log
# source for the cost of up to 10 extra minutes' stale-price latency.
# Default 1 = every pass, exactly the pre-2.7.0 behavior. Counter lives
# in STATE_DIR (per-instance); --summary and --dry-run route through
# send_summary's direct check_price call and always check.
maybe_check_price() {
    local n="${PRICE_CHECK_EVERY:-1}"
    if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -le 1 ]; then
        check_price
        return
    fi
    local cfile="$STATE_DIR/price_check_counter" count=0
    [ -f "$cfile" ] && count=$(cat "$cfile" 2>/dev/null)
    [[ "$count" =~ ^[0-9]+$ ]] || count=0
    count=$(( (count + 1) % n ))
    echo "$count" > "$cfile"
    [ "$count" -eq 0 ] && check_price
}

# --- Check 7: Memory usage ---
check_memory() {
    local mem_pct
    mem_pct=$(free | awk '/Mem:/ {printf "%.0f", $3/$2 * 100}')

    if ! [[ "$mem_pct" =~ ^[0-9]+$ ]]; then
        DETAILS+="⚠️  Memory: could not query\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    if [ "$mem_pct" -gt "$MEM_THRESHOLD" ]; then
        if should_alert "high_memory"; then
            alert_yellow "⚠️  High Memory" "Memory usage at ${mem_pct}%."
        fi
        DETAILS+="⚠️  Memory: ${mem_pct}% used\n"
        WARNINGS=$((WARNINGS + 1))
    else
        clear_alert "high_memory" > /dev/null 2>&1
        DETAILS+="✅ Memory: ${mem_pct}% used\n"
    fi
}

# --- Check 12: Swap pressure (v2.4; pressure-gated in v2.6.2) ---
# v2.4 fired a yellow alert whenever swap usage exceeded SWAP_THRESHOLD_MB.
# v2.6.2 fixes a false positive Aussie Epic hit: a filled swap is NOT the
# same as memory pressure. After a -reindex (or any heavy transient) the
# kernel can page several GB out to swap and never page it back in — the
# fill just sits there, stale, long after the pressure ended. On a box
# later upgraded from 16GB to 32GB RAM this produced a permanent red swap
# alert while RAM sat at 40% used and nothing was actually stalling.
#
# So when swap is filled we now gate the alert on *current* pressure using
# two independent signals — either one firing raises the alert:
#   (1) PSI — /proc/pressure/memory "some avg10" > PSI_SWAP_THRESHOLD.
#       Linux 4.20+ gold standard: real stall time (%) in the last 10s.
#   (2) RAM headroom — RAM usage >= SWAP_MEM_HEADROOM_PCT.
#       Backstop for the (rare) kernel without PSI.
# If both signals are quiet, the fill is stale: shown as a 🔵 line, not a
# warning, and any prior swap alert is cleared. If neither signal can be
# measured we fail safe and alert exactly as v2.4 did. Companion to the
# OOM protection in the hardening guide.
check_swap() {
    local swap_total_mb swap_used_mb
    swap_total_mb=$(free -m | awk '/Swap:/ {print $2}')
    swap_used_mb=$(free -m | awk '/Swap:/ {print $3}')

    # No swap configured — skip silently in normal checks, note in summary
    if [ "$swap_total_mb" -eq 0 ] 2>/dev/null; then
        DETAILS+="🔵 Swap: not configured\n"
        return
    fi

    # Swap at/below threshold — definitively fine. Clear any prior alert.
    if [ "$swap_used_mb" -le "$SWAP_THRESHOLD_MB" ]; then
        if clear_alert "swap_pressure"; then
            alert_green "✅ Swap Pressure Cleared" "Swap usage back to ${swap_used_mb}MB of ${swap_total_mb}MB."
        fi
        DETAILS+="✅ Swap: ${swap_used_mb}MB / ${swap_total_mb}MB\n"
        return
    fi

    # Swap is filled. Decide whether it reflects real *current* pressure.
    local mem_pct pressure=0 have_signal=0 reason="" psi_avg10="" stale_note=""

    # Signal 1: RAM headroom. RAM "used" already excludes buff/cache in
    # modern `free`, so this is genuinely-used memory, not disk cache.
    mem_pct=$(free | awk '/Mem:/ {printf "%.0f", $3/$2 * 100}')
    if [ -n "$mem_pct" ] && [ "$mem_pct" -ge 0 ] 2>/dev/null; then
        have_signal=1
        stale_note="RAM ${mem_pct}%"
        if [ "$mem_pct" -ge "$SWAP_MEM_HEADROOM_PCT" ] 2>/dev/null; then
            pressure=1
            reason="RAM ${mem_pct}%"
        fi
    fi

    # Signal 2: PSI (Linux 4.20+). "some avg10" is a float like 0.00/12.34.
    if [ -r /proc/pressure/memory ]; then
        psi_avg10=$(awk '/^some/ {for (i=1;i<=NF;i++) if ($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i; exit}}' /proc/pressure/memory 2>/dev/null)
        if [ -n "$psi_avg10" ]; then
            have_signal=1
            stale_note="${stale_note:+$stale_note, }PSI ${psi_avg10}"
            if awk "BEGIN{exit !($psi_avg10 > $PSI_SWAP_THRESHOLD)}" 2>/dev/null; then
                pressure=1
                reason="${reason:+$reason, }PSI some avg10=${psi_avg10}"
            fi
        fi
    fi

    if [ "$pressure" -eq 1 ]; then
        if should_alert "swap_pressure"; then
            alert_yellow "⚠️  Swap Pressure" "Swap usage: ${swap_used_mb}MB of ${swap_total_mb}MB with active memory pressure (${reason}). Check running processes."
        fi
        DETAILS+="⚠️  Swap: ${swap_used_mb}MB / ${swap_total_mb}MB used (pressure! — ${reason})\n"
        WARNINGS=$((WARNINGS + 1))
    elif [ "$have_signal" -eq 0 ]; then
        # No pressure signal measurable — fail safe, alert as v2.4 did.
        if should_alert "swap_pressure"; then
            alert_yellow "⚠️  Swap Pressure" "Swap usage: ${swap_used_mb}MB of ${swap_total_mb}MB (pressure signal unavailable). Check running processes."
        fi
        DETAILS+="⚠️  Swap: ${swap_used_mb}MB / ${swap_total_mb}MB used (filled; pressure unverifiable)\n"
        WARNINGS=$((WARNINGS + 1))
    else
        # Filled but stale — no active pressure. Clear any prior alert.
        if clear_alert "swap_pressure"; then
            alert_green "✅ Swap Pressure Cleared" "Swap still at ${swap_used_mb}MB of ${swap_total_mb}MB but no active pressure (${stale_note}). Likely a stale fill from a past reindex/verify."
        fi
        DETAILS+="🔵 Swap: ${swap_used_mb}MB / ${swap_total_mb}MB used (stale — ${stale_note})\n"
    fi
}

# --- Check 8: Systemd service status (summary only) ---
# v2.5: Reads SERVICE_NAME config var (defaults to digibyted.service).
#       Adds DD_ACTIVE guard for oracle process (standby → INFO not warn).
# v2.5.2: Skips systemd unit check with INFO line when the Qt wallet is
#         the running daemon (Qt typically runs outside systemd).
check_services() {
    local dgb_status oracle_status service_name
    service_name="${SERVICE_NAME:-digibyted.service}"

    # v2.6.3: explicit opt-out for operators who deliberately run headless
    # WITHOUT systemd (tmux/screen, Docker, runit, a hand-started -daemon).
    # SERVICE_NAME="none" (or "skip"/"disabled") replaces the systemd check
    # with an informational line instead of a red on a missing/idle unit.
    # The daemon and oracle-process checks still run — only the systemd
    # unit lookup is suppressed.
    case "$service_name" in
        none|None|NONE|skip|Skip|SKIP|disabled|Disabled|DISABLED)
            DETAILS+="🔵 Systemd: check disabled (SERVICE_NAME=\"none\")\n"
            ;;
        *)
            # v2.5.2: Skip systemd unit check when the Qt wallet is the
            # running daemon — most Qt operators launch the GUI outside
            # systemd, so `systemctl is-active` on the headless unit is a
            # misleading red.
            if [ "${DETECTED_DAEMON:-}" = "digibyte-qt" ]; then
                DETAILS+="🔵 Systemd: n/a — Qt wallet is the running daemon\n"
            else
                dgb_status=$(systemctl is-active "$service_name" 2>/dev/null)
                if [ "$dgb_status" = "active" ]; then
                    DETAILS+="✅ ${service_name}: active\n"
                else
                    DETAILS+="🔴 ${service_name}: $dgb_status\n"
                    ISSUES=$((ISSUES + 1))
                fi
            fi
            ;;
    esac

    # v2.11.4: the RPC line already says so, and "standby" would be wrong.
    if [ "${RPC_OK:-true}" != true ]; then return; fi

    oracle_status=$($CLI $WALLET_FLAG listoracle 2>/dev/null | jq -r ".running // \"unknown\"" 2>/dev/null)

    if [ "$DD_ACTIVE" = "false" ]; then
        DETAILS+="🔵 Oracle process: standby (DigiDollar deployment: $DD_STATUS)\n"
    elif [ "$oracle_status" = "true" ]; then
        DETAILS+="✅ Oracle process: running\n"
    else
        DETAILS+="⚠️  Oracle process: $oracle_status\n"
        WARNINGS=$((WARNINGS + 1))
    fi
}

# --- Check 9: Node version (summary only; + latest-release comparison, v2.6.3) ---
# v2.5: Read version via RPC (getnetworkinfo → .subversion) instead of
# `digibyted --version`. The old approach pulled whichever `digibyted`
# lived in $PATH, which read the wrong binary in dual-daemon setups.
# v2.6.2: strip the bitcoin-legacy /Name:Version/ wrapper for display.
# v2.6.3: compare the running version against the latest DigiByte Core
# release on GitHub and colour the icon accordingly:
#   ✅ green  — running the latest release (or newer, e.g. an RC ahead)
#   🔵 blue   — a newer release exists ("... — vX.Y.Z available")
#   🔵 blue   — can't determine latest (offline, API down, check disabled):
#              falls back to the plain v2.6.2 info line, no note.
check_version() {
    local version running_ver display_ver latest_ver
    version=$($CLI getnetworkinfo 2>/dev/null | jq -r .subversion 2>/dev/null)
    if [ -z "$version" ] || [ "$version" = "null" ]; then
        return
    fi

    # Bare numeric running version for comparison: /DigiByte:9.26.4/ -> 9.26.4
    running_ver=$(printf '%s' "$version" | sed -n 's|^/[^:]*:\(.*\)/$|\1|p')

    # Display label (v2.6.2): /DigiByte:9.26.4/ -> DigiByte: v9.26.4
    display_ver=$(printf '%s' "$version" | sed 's|^/\([^:]*\):\(.*\)/$|\1: v\2|')

    latest_ver=$(get_latest_digibyte_release)

    if [ -n "$latest_ver" ] && [ -n "$running_ver" ]; then
        local newest
        newest=$(printf '%s\n%s\n' "$running_ver" "$latest_ver" | sort -V | tail -1)
        if [ "$running_ver" = "$latest_ver" ] || [ "$newest" = "$running_ver" ]; then
            # running >= latest — up to date
            DETAILS+="✅ $display_ver\n"
        else
            # a newer release is out
            DETAILS+="🔵 $display_ver — v${latest_ver} available\n"
        fi
    else
        # can't determine latest — fail safe to the plain info line
        DETAILS+="🔵 $display_ver\n"
    fi
}

# --- Check 10: NTP time sync ---
# v2.5.4: degrades to "could not verify" on systems without timedatectl
# (containers, minimal images) instead of firing a false desync alert.
check_ntp() {
    if ! command -v timedatectl &>/dev/null; then
        DETAILS+="⚠️  NTP: could not verify (timedatectl not available)\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    local synced
    synced=$(timedatectl status 2>/dev/null | grep -c "synchronized: yes")

    if [ "$synced" -eq 0 ]; then
        if should_alert "ntp_desync"; then
            alert_yellow "⚠️  NTP Desync" "System clock is NOT synchronized. Oracle timestamps may drift. Run: sudo timedatectl set-ntp on"
        fi
        DETAILS+="⚠️  NTP: NOT synchronized\n"
        WARNINGS=$((WARNINGS + 1))
    else
        if clear_alert "ntp_desync"; then
            alert_green "✅ NTP Recovered" "System clock is synchronized again."
        fi
        DETAILS+="✅ NTP: synchronized\n"
    fi
}

# --- Quorum state machine helpers (v2.1) ---
# Maps quorum band names to numeric severity for comparison.
# Higher number = worse condition.
band_severity() {
    case "$1" in
        green)    echo 0 ;;
        yellow)   echo 1 ;;
        red)      echo 2 ;;
        critical) echo 3 ;;
        *)        echo 0 ;;
    esac
}

# --- Check 11: Quorum margin tracking (v2.0, closes #6) ---
# Counts how many oracles are actively reporting prices across the network.
# Compares against the on-chain quorum threshold from getdigidollardeploymentinfo.
# Also reports MuSig2 session health in the summary line.
#
# Alert bands (configurable via QUORUM_GREEN and QUORUM_YELLOW in config):
#   >= QUORUM_GREEN ............ Green — comfortable
#   >= QUORUM_YELLOW ........... Yellow — getting thin
#   >= consensus_required ...... Red — at quorum edge
#   < consensus_required ....... CRITICAL — DD may halt
#
# RPC FIELD NAMES (confirmed on RC44 testnet26 2026-06-09):
#   getdigidollardeploymentinfo → oracle_consensus_required, oracle_total_slots,
#     musig2_session.epoch, musig2_session.state ("complete"/other),
#     musig2_session.nonce_count, musig2_session.partial_sig_count,
#     musig2_session.creation_height
#   getoracles true → array of objects, each with heartbeat_status field
#     "reporting" = heartbeat_status == "fresh" (online + signed heartbeat
#     within the last 30 min). Stable across MuSig2 round transitions,
#     unlike last_price_usd which used to reset mid-round.
#
# Debug commands (if something looks wrong):
#   digibyte-cli -testnet getdigidollardeploymentinfo | jq .
#   digibyte-cli -testnet getoracles true | jq '.[0]'
#
# v2.7.0 / v9.26.5 SHAPE NOTE (PR #429, BIP90 burial): the burial removes
# the BIP9 *signaling* fields from getdigidollardeploymentinfo — this
# check never read those. The fields it does read
# (oracle_consensus_required, oracle_total_slots, musig2_session.*) are
# DD-roster/session data, not signaling data, and persist in the buried
# shape per the v9.26.5 release notes. Belt-and-braces: every read below
# already carries a jq fallback (// 7, // 35, // "?"), so if a future
# release drops one, the quorum math degrades to the correct mainnet
# constants and the MuSig2 line degrades to a visible ⚠️ "could not
# parse" — never a crash, never a silent wrong alert.
check_quorum() {
    # --- Migration: clean up v2.0 state files (runs once, harmless after) ---
    # v2.5.4: skipped in dry-run — dry-run must not touch state.
    if [ "$DRY_RUN" != true ]; then
        rm -f "$STATE_DIR/quorum_yellow" "$STATE_DIR/quorum_red" "$STATE_DIR/quorum_critical"
    fi

    # --- Step 1: Get deployment info (quorum threshold + MuSig2 session) ---
    local deploy_info
    deploy_info=$($CLI getdigidollardeploymentinfo 2>/dev/null)

    if [ $? -ne 0 ] || [ -z "$deploy_info" ]; then
        DETAILS+="⚠️  Quorum: could not query deployment info\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    local consensus_required total_slots
    consensus_required=$(echo "$deploy_info" | jq -r '.oracle_consensus_required // 7' 2>/dev/null)
    total_slots=$(echo "$deploy_info" | jq -r '.oracle_total_slots // 35' 2>/dev/null)

    # MuSig2 session health — included in summary line
    # Field names confirmed against RC44 testnet26 output (2026-06-09):
    #   .musig2_session.epoch             = signing epoch number
    #   .musig2_session.state             = "complete" / other (string, not boolean)
    #   .musig2_session.nonce_count       = nonces collected
    #   .musig2_session.partial_sig_count = partial sigs collected
    #   .musig2_session.creation_height   = block height when session was created
    local musig_epoch musig_state musig_nonces musig_sigs musig_detail
    musig_epoch=$(echo "$deploy_info" | jq -r '.musig2_session.epoch // "?"' 2>/dev/null)
    musig_state=$(echo "$deploy_info" | jq -r '.musig2_session.state // "?"' 2>/dev/null)
    musig_nonces=$(echo "$deploy_info" | jq -r '.musig2_session.nonce_count // "?"' 2>/dev/null)
    musig_sigs=$(echo "$deploy_info" | jq -r '.musig2_session.partial_sig_count // "?"' 2>/dev/null)

    # v2.5.6: musig_detail now carries its own status icon so the line
    # renders consistently alongside the other ✅/🔵/⚠️  health lines
    # instead of floating with a bare three-space indent. Icon captures
    # session state — no need for the trailing ✓ or "($state)" suffix.
    # v2.11.1: nonces_complete and signing are normal phases of every
    # epoch, so they are ✅ too. During nonces_complete the nonce count is
    # roster-wide (the signer set is not chosen yet), so dividing it by the
    # 7-signer threshold printed "34/7". It prints as a raw count instead.
    # Any other state is not judged and stays 🔵.
    if [ "$musig_state" = "complete" ]; then
        musig_detail="✅ MuSig2: epoch $musig_epoch, ${musig_nonces}/${consensus_required} nonces, ${musig_sigs}/${consensus_required} sigs"
    elif [ "$musig_state" = "nonces_complete" ]; then
        musig_detail="✅ MuSig2: epoch $musig_epoch, nonces_complete, ${musig_nonces} nonces in, ${musig_sigs}/${consensus_required} sigs"
    elif [ "$musig_state" = "signing" ]; then
        musig_detail="✅ MuSig2: epoch $musig_epoch, signing, ${musig_nonces}/${consensus_required} nonces, ${musig_sigs}/${consensus_required} sigs"
    elif [ "$musig_epoch" != "?" ]; then
        musig_detail="🔵 MuSig2: epoch $musig_epoch, ${musig_nonces}/${consensus_required} nonces, ${musig_sigs}/${consensus_required} sigs — $musig_state"
    else
        musig_detail="⚠️  MuSig2: could not parse session"
    fi

    # --- Step 2: Count reporting oracles ---
    local oracles
    oracles=$($CLI getoracles true 2>/dev/null)

    if [ $? -ne 0 ] || [ -z "$oracles" ]; then
        if [ "$DD_ACTIVE" = "false" ]; then
            DETAILS+="🔵 Quorum: standby (DigiDollar deployment: $DD_STATUS)\n"
            return
        fi
        DETAILS+="⚠️  Quorum: could not query oracles\n"
        WARNINGS=$((WARNINGS + 1))
        return
    fi

    # Total oracles returned by getoracles true (active roster)
    local roster_count reporting
    roster_count=$(echo "$oracles" | jq 'length' 2>/dev/null)

    # Count oracles with fresh heartbeats as "reporting" (v2.2)
    # heartbeat_status "fresh" = online + signed heartbeat within 30 min.
    # This matches the dashboard's "Online Heartbeats" count and is stable
    # across MuSig2 round transitions (unlike last_price_usd which resets).
    reporting=$(echo "$oracles" | jq '[.[] | select(.heartbeat_status == "fresh")] | length' 2>/dev/null)

    # Fallback: if jq filter fails (field name mismatch), use roster count
    if [ -z "$reporting" ] || [ "$reporting" = "null" ]; then
        reporting="$roster_count"
        DETAILS+="⚠️  Quorum: could not count reporting oracles (heartbeat_status field missing?) — using roster count\n"
        WARNINGS=$((WARNINGS + 1))
    fi

    # --- Step 3: Determine raw quorum band ---
    local raw_band
    if [ "$reporting" -lt "$consensus_required" ]; then
        raw_band="critical"
    elif [ "$reporting" -lt "$QUORUM_YELLOW" ]; then
        raw_band="red"
    elif [ "$reporting" -lt "$QUORUM_GREEN" ]; then
        raw_band="yellow"
    else
        raw_band="green"
    fi

    # --- Step 4: Read previous state ---
    local state_file="$STATE_DIR/quorum_state"
    local prev_band="green" prev_time=0
    if [ -f "$state_file" ] && [ "$DRY_RUN" != true ]; then
        prev_band=$(awk '{print $1}' "$state_file" 2>/dev/null)
        prev_time=$(awk '{print $2}' "$state_file" 2>/dev/null)
        # Validate — default to green/0 if file is corrupt
        case "$prev_band" in green|yellow|red|critical) ;; *) prev_band="green" ;; esac
        [[ "$prev_time" =~ ^[0-9]+$ ]] || prev_time=0
    fi

    local raw_sev prev_sev now
    raw_sev=$(band_severity "$raw_band")
    prev_sev=$(band_severity "$prev_band")
    now=$(date +%s)

    # --- Step 5: Apply hysteresis to recovery ---
    # When recovering (raw is better than previous), require the count
    # to exceed the threshold by QUORUM_HYSTERESIS to actually transition.
    # This creates a dead zone that absorbs oscillation at boundaries.
    local effective_band="$raw_band"

    if [ "$raw_sev" -lt "$prev_sev" ] && [ "${QUORUM_HYSTERESIS:-0}" -gt 0 ] && [ "$DRY_RUN" != true ]; then
        local green_recover=$(( QUORUM_GREEN + QUORUM_HYSTERESIS ))
        local yellow_recover=$(( QUORUM_YELLOW + QUORUM_HYSTERESIS ))
        local red_recover=$(( consensus_required + QUORUM_HYSTERESIS ))

        # Evaluate what band the count actually clears with hysteresis applied.
        # Work from best to worst — first threshold met determines the band.
        # This correctly handles multi-band recovery (e.g. critical→green at 25/35).
        if [ "$reporting" -ge "$green_recover" ]; then
            effective_band="green"
        elif [ "$reporting" -ge "$yellow_recover" ]; then
            effective_band="yellow"
        elif [ "$reporting" -ge "$red_recover" ]; then
            effective_band="red"
        else
            effective_band="critical"
        fi
    fi

    local eff_sev
    eff_sev=$(band_severity "$effective_band")

    # --- Step 6: Decide whether to notify ---
    local should_notify=false update_state=false

    if [ "$DRY_RUN" = true ]; then
        # Dry-run: always "notify" (prints to terminal), never update state
        should_notify=true
    elif [ "$effective_band" != "$prev_band" ]; then
        if [ "$eff_sev" -gt "$prev_sev" ]; then
            # ESCALATION — always notify immediately, no cooldown
            should_notify=true
            update_state=true
        else
            # RECOVERY — check cooldown timer
            local elapsed=$(( now - prev_time ))
            local cooldown_secs=$(( ${QUORUM_COOLDOWN:-30} * 60 ))

            if [ "${QUORUM_COOLDOWN:-30}" -le 0 ] || [ "$prev_time" -eq 0 ] || [ "$elapsed" -ge "$cooldown_secs" ]; then
                should_notify=true
                update_state=true
            fi
            # If in cooldown: don't notify, don't update state.
            # Keeps "last notified" band so system doesn't silently oscillate.
        fi
    fi

    # --- Step 7: Fire alerts ---
    if [ "$should_notify" = true ] && [ "$effective_band" != "$prev_band" ]; then
        if [ "$eff_sev" -gt "$prev_sev" ]; then
            # Escalation alerts (getting worse)
            case "$effective_band" in
                critical)
                    alert_red "💀 QUORUM LOST" "Only $reporting/$total_slots oracles reporting. Need $consensus_required for consensus. DigiDollar signing may be halted!"
                    ;;
                red)
                    alert_red "🔴 Quorum At Edge" "Only $reporting/$total_slots oracles reporting (need $consensus_required). Network at risk if more drop."
                    ;;
                yellow)
                    alert_yellow "⚠️  Quorum Getting Thin" "$reporting/$total_slots oracles reporting (need $consensus_required). Comfortable is ${QUORUM_GREEN}+."
                    ;;
            esac
        else
            # Recovery alerts (getting better)
            case "$effective_band" in
                green)
                    alert_green "✅ Quorum Healthy" "$reporting/$total_slots reporting — comfortable margin."
                    ;;
                yellow)
                    alert_green "✅ Quorum Margin Improving" "$reporting/$total_slots reporting — no longer at edge."
                    ;;
                red)
                    alert_green "✅ Quorum Recovering" "Up to $reporting/$total_slots reporting (need $consensus_required). Still at edge, but improving."
                    ;;
            esac
        fi
    fi

    # --- Step 8: Update state file ---
    if [ "$update_state" = true ]; then
        echo "$effective_band $now" > "$state_file"
    fi

    # --- Step 9: Update DETAILS for summary ---
    case "$effective_band" in
        critical)
            DETAILS+="💀 Quorum: $reporting/$total_slots reporting (need $consensus_required) — CRITICAL\n"
            ISSUES=$((ISSUES + 1))
            ;;
        red)
            DETAILS+="🔴 Quorum: $reporting/$total_slots reporting (need $consensus_required) — at edge\n"
            ISSUES=$((ISSUES + 1))
            ;;
        yellow)
            DETAILS+="⚠️  Quorum: $reporting/$total_slots reporting (need $consensus_required) — getting thin\n"
            WARNINGS=$((WARNINGS + 1))
            ;;
        green)
            DETAILS+="✅ Quorum: $reporting/$total_slots reporting (need $consensus_required) — healthy\n"
            ;;
    esac
    DETAILS+="$musig_detail\n"
}

# ============================================================================
# SUMMARY REPORT (--summary and --dry-run)
# ============================================================================

send_summary() {
    SUMMARY_MODE=true         # v2.11.0: census debounce is read-only here
    check_digidollar_active   # v2.5: must run before oracle-dependent checks
    check_daemon || return
    if check_rpc; then        # v2.11.4: skip what needs RPC when there is none
        check_oracle
        check_chain
        check_peers
        check_peer_versions   # v2.11.0: Check 14 — peer version census (card v2.11.1)
        check_price
        check_dd_economy      # v2.9.0: #40 — summary only, never run_checks()
    fi
    check_disk
    check_debuglog            # v2.7.0: Check 13 — debug.log watchdog
    rotate_debuglog           # v2.7.0: safe auto-rotation (default ON)
    check_memory
    check_swap                # v2.4
    check_services
    if [ "$RPC_OK" = true ]; then check_version; fi
    check_ntp
    if [ "$RPC_OK" = true ]; then check_quorum; fi

    local color=65280  # green
    local status="✅ All Systems Healthy"

    if [ $ISSUES -gt 0 ]; then
        color=16711680  # red
        local issue_word="Issues"; [ "$ISSUES" -eq 1 ] && issue_word="Issue"
        status="🔴 $ISSUES $issue_word Detected"
    elif [ $WARNINGS -gt 0 ]; then
        color=16776960  # yellow
        local warn_word="Warnings"; [ "$WARNINGS" -eq 1 ] && warn_word="Warning"
        status="⚠️  $WARNINGS $warn_word"
    fi

    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    local uptime_str
    uptime_str=$(uptime -p 2>/dev/null || uptime)

    local desc
    desc=$(echo -e "$DETAILS\n⏱️ Uptime: $uptime_str")

    if [ "$DRY_RUN" = true ] || [ -z "$DISCORD_WEBHOOK" ]; then
        echo "======================================="
        echo " ${NETWORK_TAG:-Oracle} Health Summary — $status — $(date)"
        echo "======================================="
        echo -e "$desc"
        echo "======================================="
        # v2.6.0: no webhook configured but email is → still email the
        # summary (email-only operators are the point of #17). Dry-run
        # is handled inside send_email (prints, sends nothing).
        if [ "$DRY_RUN" != true ] && [ "${EMAIL_ENABLED}" = "true" ]; then
            send_email "$status — Health Summary" "$desc"
        fi
        return
    fi

    # v2.6.0: email fires alongside the Discord card. send_email
    # prefixes NETWORK_LABEL itself (chokepoint), so the subject passed
    # here is label-free to avoid doubling.
    send_email "$status — Health Summary" "$desc"

    # v2.5.4: payload built with jq -n (matches send_discord hardening).
    # v2.6.0: footer via build_footer() — two lines when an update exists.
    # v2.9.0 (#41): the network leads the title now, matching every alert
    # card and email subject. Two healthy instances used to open with an
    # identical 24-character run and differ only by one word mid-string.
    # Status moves to the tail, where the embed border color already
    # carries it.
    local payload
    payload=$(jq -n \
        --arg title "${NETWORK_TAG:-Oracle} Health Summary — $status" \
        --arg desc "$desc" \
        --argjson color "$color" \
        --arg footer "$(build_footer)" \
        --arg ts "$timestamp" \
        '{embeds: [{title: $title, description: $desc, color: $color, footer: {text: $footer}, timestamp: $ts}]}')
    discord_post "$payload" now
}

# ============================================================================
# MAIN — Normal health check (alerts only on problems/recovery)
# ============================================================================

# --- Pre-flight: DigiDollar activation status (v2.5) ---
# Sets globals DD_STATUS and DD_ACTIVE so other checks know whether to
# alert on missing oracle data (post-activation) or downgrade to info
# (pre-activation). Called first from both run_checks() and send_summary()
# — the --dry-run and --summary flags route through send_summary, so the
# pre-flight must live in both paths. Always succeeds; DD_ACTIVE defaults
# to "false" if the RPC fails or DigiDollar is not yet deployed.
check_digidollar_active() {
    local deploy_info
    # v2.11.4: 60 s limit. digibyte-cli waits 15 minutes by default, so a
    # hung daemon would hold this pass and delay Node Not Answering.
    deploy_info=$($CLI -rpcclienttimeout=60 getdigidollardeploymentinfo 2>/dev/null)
    # v2.11.2: kept for the DD economy line, which needs the MuSig2 round
    # state and must read it BEFORE getdigidollarstats (see dd_epoch_wait).
    DD_DEPLOY_INFO="$deploy_info"

    if [ -z "$deploy_info" ]; then
        DD_STATUS="unknown"
        DD_ACTIVE="false"
        return
    fi

    # v2.7.0: v9.26.5 (PR #429) buries the DigiDollar deployment (BIP90)
    # and reshapes this RPC to {enabled, type:"buried",
    # status:"active"|"defined", activation_height} — the BIP9 signaling
    # fields (bit, statistics, since) are gone. The buried shape KEEPS a
    # status field, so the primary read below works for both v9.26.4 and
    # v9.26.5 nodes. The fallback additionally accepts the generic buried
    # form ({type:"buried", active:true}) should status ever be absent,
    # so daemon and monitor can be upgraded in either order.
    DD_SHAPE=$(echo "$deploy_info" | jq -r '.type // "bip9"' 2>/dev/null)
    DD_STATUS=$(echo "$deploy_info" | jq -r '.status // empty' 2>/dev/null)
    if [ -z "$DD_STATUS" ] || [ "$DD_STATUS" = "null" ]; then
        if [ "$DD_SHAPE" = "buried" ] && \
           [ "$(echo "$deploy_info" | jq -r '.active // false' 2>/dev/null)" = "true" ]; then
            DD_STATUS="active"
        else
            DD_STATUS="unknown"
        fi
    fi

    if [ "$DD_STATUS" = "active" ]; then
        DD_ACTIVE="true"
    else
        DD_ACTIVE="false"
    fi
}

run_checks() {
    outbox_flush              # v2.11.5: first, before anything can return early
    check_digidollar_active   # v2.5: must run before oracle-dependent checks
    # v2.11.4: a dead process has its own card, so its passes don't count
    # toward Node Not Answering when the daemon comes back and loads.
    # v2.11.5: nor toward Oracle Not Running.
    check_daemon || { rm -f "$STATE_DIR/rpc_fail_streak" "$STATE_DIR/oracle_fail_streak"; return; }
    if check_rpc; then        # v2.11.4: skip what needs RPC when there is none
        check_oracle
        check_chain
        check_peers
        check_peer_versions   # v2.11.0: Check 14 — alert + debounce owner
        maybe_check_price     # v2.7.0: PRICE_CHECK_EVERY gate around Check 5
    else
        rm -f "$STATE_DIR/oracle_fail_streak"   # v2.11.5: that outage has its own card
    fi
    check_disk
    check_debuglog            # v2.7.0: Check 13 — debug.log watchdog
    rotate_debuglog           # v2.7.0: safe auto-rotation (default ON)
    check_memory
    check_swap                # v2.4
    check_ntp
    if [ "$RPC_OK" = true ]; then check_quorum; fi
}

# ============================================================================
# ENTRY POINT
# ============================================================================

case "$ACTION_FLAG" in
    --summary)
        send_summary
        ;;
    --dry-run)
        DRY_RUN=true
        send_summary
        ;;
    --test)
        echo "Testing Discord webhook..."
        if [ -z "$DISCORD_WEBHOOK" ]; then
            echo "ERROR: DISCORD_WEBHOOK is not set."
            echo "Configure it in: $CONFIG_FILE"
            exit 1
        fi
        # v2.5.4: label lives in the title only (send_discord prefixes
        # NETWORK_LABEL) — no more "Mainnet — ... Mainnet monitor..." doubling.
        # v2.11.5: say what Discord answered. A test card is never queued.
        DISCORD_NO_OUTBOX=true
        alert_blue "🔧 Test Alert" "Oracle monitor is configured and working! $(date)"
        if [ "${EMAIL_ENABLED}" = "true" ]; then
            echo "(Email is enabled — a test email was sent too. To test email alone: $0 --test-email)"
        fi
        case "$DISCORD_CODE" in
            2??)
                echo "✓ Discord accepted the test card. Check your channel." ;;
            000|"")
                echo "✗ No answer from Discord. Check the connection, and DISCORD_WEBHOOK in: $CONFIG_FILE"
                exit 1 ;;
            401|403|404)
                echo "✗ Discord refused the card (HTTP $DISCORD_CODE). The webhook was deleted or the URL is wrong."
                echo "  Set DISCORD_WEBHOOK in: $CONFIG_FILE"
                exit 1 ;;
            *)
                echo "✗ Discord did not take the card (HTTP $DISCORD_CODE). Try again in a few minutes."
                exit 1 ;;
        esac
        ;;
    --test-email)
        echo "Testing email configuration..."
        if [ "${EMAIL_ENABLED}" != "true" ]; then
            echo "ERROR: EMAIL_ENABLED is not set to true."
            echo "       Set it in: $CONFIG_FILE"
            exit 1
        fi
        if [ -z "$EMAIL_TO" ] || [ -z "$SMTP_USER" ] || [ -z "$SMTP_PASS" ]; then
            echo "ERROR: EMAIL_TO, SMTP_USER, and SMTP_PASS must all be set."
            echo "       Configure them in: $CONFIG_FILE"
            exit 1
        fi
        if ! curl --version 2>/dev/null | grep -qi smtp; then
            echo "ERROR: this curl build has no SMTP support."
            echo "       Check: curl --version | grep -i smtp"
            exit 1
        fi
        echo "Sending test email to $EMAIL_TO via ${SMTP_SERVER}:${SMTP_PORT}..."
        if send_email "🔧 Test Email" "Oracle monitor email alerts are configured and working."; then
            echo "✓ Test email sent — check your inbox (and spam folder)."
            echo "  Sent means your SMTP server accepted it. If it lands in spam or never"
            echo "  arrives, see: https://github.com/BaumerCrypto/digidollar-oracle-tools#email-lands-in-spam-or-never-arrives"
        else
            echo "✗ Send failed. Check SMTP settings in: $CONFIG_FILE"
            echo "  Common issues:"
            echo "    - Gmail: SMTP_PASS must be an App Password, not your account password"
            echo "      (Google Account > Security > 2-Step Verification, then App passwords)"
            echo "    - Outlook/365: SMTP_SERVER=smtp.office365.com, SMTP_PORT=587"
            echo "    - Wrong SMTP_PORT for your provider (587=STARTTLS, 465=implicit TLS)"
            echo "    - Firewall blocking outbound port ${SMTP_PORT} (check: ufw status)"
            exit 1
        fi
        ;;
    *)
        run_checks
        ;;
esac
