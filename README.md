# bloodguard

<p align="center">
  <img src="assets/bloodguard-logo.svg" alt="bloodguard logo" width="440">
</p>

> [!WARNING]
> **Experimental — not production ready.** bloodguard is an experimental
> rewrite of SSHGuard on top of the Blood programming language, which is
> itself pre-alpha. Expect bugs, rough edges and breaking changes; use
> upstream SSHGuard for production deployments and evaluate bloodguard in
> a test environment first.

A Linux-only rewrite of [SSHGuard](https://sshguard.net) in the
[Blood](https://github.com/anomalyco/blood) programming language.

bloodguard protects hosts from brute-force attacks against SSH and other
network services. It reads log files as they are written, recognizes attack
messages for ~28 services, scores attackers by dangerousness, and blocks
repeat offenders with the host firewall — iptables, ipset, nftables, or
firewalld. Blocks expire exactly at their pardon time (no polling);
repeat offenders are blocked for progressively longer, and the worst ones can
be blacklisted permanently.

## Why bloodguard is better than SSHGuard

bloodguard is a faithful behavioral port — the same log messages, the same
scoring rules, the same `sshg-fw` protocol, validated line-by-line against
SSHGuard's own 219-case parser corpus (`reference/tests.txt` — a local,
untracked copy of the upstream sources; the test skips when it is absent) —
but it fixes long-standing upstream deficiencies and is built on a language
that rules out whole classes of bugs.

### What the Blood language gives us

* **Memory safety without a garbage collector.** No manual `malloc`/`free`,
  no buffer overruns, no use-after-free; indexing is bounds-checked. The
  original's IPv6 token leak (upstream #20) is a bug class that cannot be
  expressed here. `str` and `Vec` are owned inline buffers — no hidden
  refcounts, no copy-on-write, no GC pauses.
* **Linear types for resource lifecycle.** Channels, sinks, child-process
  handles, tasks and file descriptors are linear values: the compiler
  forces each to be consumed exactly once, so a forgotten child, a leaked
  fd or a dropped channel is a compile error rather than a production leak.
* **Structured concurrency.** Log-source pumps, the firewall writer, the
  signal watcher and the DNS resolver are scoped tasks whose lifetime is
  tied to the daemon; joining and shutdown ordering are checked by
  construction.
* **Typed effects.** Functions declare the services they need (`needs`) and
  the failures they can raise (`fails`); effectful calls are wired
  explicitly (`provide`). The `std.Unsafe` and libc FFI boundaries
  (`getaddrinfo`, `getpwnam`/`setresuid`) are visible and audited.
* **One self-contained binary.** No shell wrapper, no separate
  parser/blocker/backend processes for the builtin backends, no shell
  scripts to install — the daemon is a single native executable. External
  `sshg-fw-*` backends still work through the unchanged protocol.
* **The config file is parsed, not executed.** The original's `sshguard.in`
  shell-sources `/etc/sshguard.conf` (arbitrary shell as root); bloodguard
  parses the same syntax in-process.

### What we fixed or improved over SSHGuard

* **Exact-time, event-driven unblocking** (#32): blocks release at the
  exact pardon second instead of up to `1 + BLOCK_TIME/2` seconds late, and
  an idle daemon makes zero wakeups (0 CPU ticks / 0 context switches over
  10 s idle).
* **Batched blacklist loading** (#18): 5000 blacklist entries load in 28
  nft invocations — or 2 `iptables-restore` / `ipset restore` calls —
  instead of one process per entry.
* **Live reloads without restart** (#17): `SIGHUP` reloads whitelist and
  blacklist files and pardons removed blacklist entries immediately.
* **Async DNS resolution**: hostname attackers resolve in a worker task
  with a TTL cache, so a slow resolver cannot stall parsing, expiry or
  signals (the original blocks per lookup).
* **Monotonic timers**: NTP or manual clock steps can no longer shorten or
  extend active blocks.
* **Bounded memory**: expiring offender history (`OFFENDER_TTL`),
  timer-driven limbo purges, table caps, a bounded log queue with
  backpressure, a bounded DNS queue and a line-length cap.
* **O(1) attack database lookups**: indexed limbo/offender/hell instead of
  the original's linear linked-list scans.
* **Parser fixes**: fractional seconds in syslog timestamps (#5) and dots
  in process names (#9).
* **Robustness and security**: fail-closed privilege drop, atomic pidfile
  with stale detection, atomic `O_APPEND` blacklist writes, validated
  blacklist addresses, atomic metrics writes, and clean shutdown even under
  a log flood.

See [Improvements over the original](#improvements-over-the-original) for
details and measurements.

## Building

Requires the Blood toolchain (tested with v0.0.26) and Clang 16+.

```
blood build     # produces ./main
blood test      # unit + corpus + end-to-end integration tests
blood check     # type/effect checking
blood lint      # lints
```

## Installing from a release (script)

Releases are automated. Cutting a release bumps the version, commits
`chore(release): vX.Y.Z`, tags and pushes:

```sh
sh scripts/release.sh patch     # or minor / major
sh scripts/release.sh current   # tag the version already in package.blood (e.g. first release 0.1.0)
```

Pushing the `v*` tag triggers `.github/workflows/release.yml`, which builds
and tests bloodguard, packages `bloodguard-linux-<arch>.tar.gz` + `.sha256`
(binary, sample config, systemd unit, `LICENSE`, `NOTICE`), generates release
notes from the conventional commits with `git-cliff` (`cliff.toml`), and
publishes the GitHub release with the artifacts attached. To build the
artifacts locally: `sh scripts/package.sh`; to attach them by hand:
`gh release create vX.Y.Z dist/bloodguard-linux-*.tar.gz dist/bloodguard-linux-*.tar.gz.sha256`
(or drag them onto a release in the GitHub web UI).

Install on a machine with a one-liner:

```sh
curl -fsSL https://raw.githubusercontent.com/braincomb/bloodguard/main/install.sh | sh
```

The installer detects Linux and the architecture, downloads the latest
release tarball, verifies its SHA-256 checksum, installs `bloodguard` to
`/usr/local/sbin` (or `~/.local/bin` when not root), and — when run as root —
installs `/etc/bloodguard.conf` (if absent) and the systemd unit. Environment
overrides: `BLOODGUARD_REPO` (default `braincomb/bloodguard`),
`BLOODGUARD_VERSION`, `BLOODGUARD_BASE_URL`, `BLOODGUARD_INSTALL_DIR`,
`BLOODGUARD_ENABLE_SERVICE=1`, `BLOODGUARD_NO_SYSTEMD=1`,
`BLOODGUARD_SKIP_VERIFY=1`.

## Usage

```
bloodguard [-v] [-h] [-c CONFIG]
           [-a BLACKLIST-THRESHOLD] [-b BLACKLIST-FILE]
           [-m BLOCK_TIME_MULTIPLIER] [-i PID-FILE] [-p BLOCK_TIME]
           [-s DETECTION_TIME] [-w IP-ADDRESS | WHITELIST-FILE]
           [-l LOG-FILE] [FILES...]
```

With no file arguments, bloodguard reads log lines from stdin (filter mode):

```
tail -f /var/log/auth.log | sudo ./main -c /etc/sshguard.conf
```

With file arguments (or `FILES` in the config), it runs `tail -F -n 0` on
them and follows rotations:

```
sudo ./main -c /etc/sshguard.conf /var/log/auth.log /var/log/nginx/access.log
```

Log lines can also come from any command via `LOGREADER` in the config (for
example `journalctl -fb -p info -n1`), exactly like the original.

### Configuration

Reads an sshguard.conf-compatible file (`/etc/sshguard.conf` by default,
override with `-c`). All keys from the original are honored:

| Key | Meaning | Default |
| --- | --- | --- |
| `THRESHOLD` | danger score that triggers a block | 30 |
| `BLOCK_TIME` | seconds a first-time offender stays blocked | 120 |
| `BLOCK_TIME_MULTIPLIER` | float escalation factor per repeat offense | 2.0 |
| `DETECTION_TIME` | seconds before unconfirmed attackers are forgotten | 1800 |
| `OFFENDER_TTL` | seconds after which idle offender history is forgotten (`0` = never) | 604800 |
| `IPV4_SUBNET` / `IPV6_SUBNET` | CIDR size of firewall blocks | 32 / 128 |
| `MASK_SUBNET_BY` | `subnet` aggregates attackers sharing a subnet | off |
| `BLACKLIST_FILE` | `threshold:path`; permanent blocks past threshold danger | off |
| `WHITELIST_FILE` | file of addresses/CIDRs/hostnames never to block | — |
| `FILES` | log files to tail | — |
| `LOGREADER` | shell command producing log lines | — |
| `BACKEND` | firewall backend path or name | — |
| `PID_FILE` | pid file path | — |
| `STATS_DIR` | directory for Prometheus metrics | — |
| `SSHGUARD_USER` | drop privileges to this user after setup | — |

Command-line flags (`-a -b -i -l -m -p -s -w -N -n -S`) match sshguard's and
override config values. `-w` may be repeated; values starting with `/` or `.`
are treated as whitelist files, anything else as a literal address, CIDR, or
hostname. Hostnames in whitelists are resolved with `getaddrinfo` at startup,
and every resolved address is whitelisted.

Environment variables: `SSHGUARD_DEBUG` (verbose logging),
`SSHGUARD_STATS_DIR` (same as `STATS_DIR`), `SSHGUARD_USER` (privilege
dropping, see below).

### Firewall backends

Set with `BACKEND` in the config. Linux backends from the original are
supported:

* `iptables` / `ip6tables` — inserts jumps into the `bloodguard` chain
* `ipset` — `bloodguard4`/`bloodguard6` hash:net sets
* `nft` (nftables) — `bloodguard` table (chain `blacklist`, set `attackers`)
* `firewalld` — permanent ipsets plus rich rules
* `null` — logs only; useful for testing

Internally, bloodguard speaks the original's firewall protocol — text lines
of `block <addr> <family> <subnet>` / `release ...` / `flush` /
`flushonexit` — into a dedicated backend writer task. For the builtin
backends above the writer acts as the backend: it initializes the firewall
at startup (the original's `fw_init`), translates each line into the
equivalent iptables/ipset/nft/firewall-cmd invocation, and flushes all
blocks when the daemon exits — even on crash-adjacent shutdown paths —
matching the original's `flushonexit` EXIT trap. The builtin backends name
their firewall objects after bloodguard (`bloodguard` chain/table/ipset
prefix); external `sshg-fw-*` scripts keep whatever names they use. Setting
up the `bloodguard` chain and jump rule itself remains the service
manager's job, exactly like the original's systemd unit.

Any other executable path is treated as an **external backend**: it is
spawned as a persistent coprocess and receives the protocol lines verbatim
on stdin, closing stdin at shutdown so the script's own exit trap can clean
up — precisely the contract of the original's `sshg-fw-*` shell backends, so
custom backends written for SSHGuard work unmodified. Non-Linux firewalls
(pf, ipfw, ipfilter) are out of scope by design.

### Privilege dropping (sandboxing)

When `SSHGUARD_USER` is set (environment, or the config key), bloodguard
spawns every privileged child first — log-source pumps and the firewall
helper/backend — then drops root privileges in the monitor process via
`initgroups` + `setresgid` + `setresuid`, mirroring the original's
`droproot()`. Firewall commands for the builtin backends are then written as
shell lines to the privileged helper process spawned before the drop, so
firewall manipulation keeps working while the parser and scoring engine run
unprivileged. External backends are coprocesses spawned before the drop and
are unaffected by it. A failed drop (unknown user) is logged and non-fatal,
like the original.

### Behavior details (matching the original)

* attackers are scored per service-specific danger; blocking at `THRESHOLD`
* first block lasts `BLOCK_TIME` seconds; repeat offenders multiply it by
  `BLOCK_TIME_MULTIPLIER` per previous offense (float, truncated per step)
* attacks are forgotten if no repeat within `DETECTION_TIME` seconds
* a block is released at the exact second its pardon time elapses (the
  original checks on a randomized sleep of `1 + rand % (1 + BLOCK_TIME/2)`
  seconds, delaying release by up to that much — see Improvements below)
* blacklisted entries are written as `time|service|kind|address` lines and
  re-blocked at startup while the file persists; `SIGHUP` re-reads the file
  live (see Improvements below)
* `127.0.0.0/8` and `::1` are always whitelisted
* hostnames (with at least one dot) in attacker positions are resolved;
  unresolvable attackers are ignored
* signals `SIGINT`/`SIGTERM` shut down cleanly: source processes are
  reaped, the firewall is flushed, and the pid file is removed; `SIGHUP`
  reloads the whitelist and blacklist in place without restarting (see
  Improvements below)
* when `STATS_DIR` is set, `sshguard_parser.prom` is rewritten every minute
  with `sshguard_logs_read_total`, `sshguard_attacks_total`, and
  `sshguard_danger_total`

### Improvements over the original

The rewrite keeps SSHGuard's observable behavior (log messages, protocol,
scoring, blacklist format) but fixes known upstream problems:

* **Precise, event-driven unblocking** (upstream issue #32). The original's
  unblock thread wakes on a randomized sleep (`1 + rand % (1 + BLOCK_TIME/2)`)
  and scans the block list — with `BLOCK_TIME=120` a block can stay active
  up to ~60 s past its pardon time, and the thread wakes even when nothing is
  blocked. bloodguard computes the earliest finite expiry and sleeps until
  exactly that second: unblocks land on time, and an idle daemon makes zero
  wakeups (verified: 0 CPU ticks and 0 context switches over 10 s idle;
  a `BLOCK_TIME=5` block releases at 6.000 s — the strict-`>` optimum).
  Signals arrive through a signalfd watcher task that wakes the loop
  immediately (SIGTERM handled in ~10 ms while idle).
* **Batched blacklist loading** (upstream issue #18: a 38k-entry blacklist
  took >10 minutes on nftables because every entry spawned one `nft`
  process). Protocol lines are drained in batches and coalesced per address
  family: nftables uses one `nft add element ... { a, b, c }` per 512
  entries, iptables uses `iptables-restore --noflush` with all `-I` lines,
  and ipset uses `ipset -exist restore` — 5000 blacklist entries now load in
  28 nft invocations (and the same batching works through the privilege-drop
  helper). firewalld keeps per-entry `firewall-cmd` calls (it has no stdin
  batch loader); external backends receive the unchanged text protocol.
* **Fractional seconds in syslog timestamps** (upstream issue #5):
  `Jun  5 12:34:56.000 host ...` (`SECONDFRAC` like ISO timestamps) now
  parses, so syslog-ng `frac_digits(3)` and rsyslog high-precision logs work.
* **Dots in process names** (upstream issue #9): `postfix-longbeach.org/smtpd`
  style names parse; the original lexer rejects them.
* **Whitelist and blacklist reload without restart** (upstream issue #17,
  extended to the blacklist). `SIGHUP` rebuilds the whitelist from its
  configured sources — `-w` files and specs, `WHITELIST_FILE`, hostnames
  re-resolved through `getaddrinfo` — and logs `whitelist reloaded: N
  entries`. Any currently blocked address the new whitelist covers is
  released immediately (a `release` goes to the firewall backend and
  `X: unblocking after N secs` is logged) instead of waiting for its block
  to expire. `SIGHUP` also re-reads `BLACKLIST_FILE`: entries newly added
  to the file are blocked immediately (`blacklist: blocking N new
  addresses`), while tracked entries removed from the file are pardoned —
  released in the firewall, removed from the block list, and their
  offender history cleared so the next attack starts from scratch instead
  of re-blacklisting instantly (`X: unblocking (removed from blacklist)`).
  The whitelist wins on overlap: a blacklisted address that becomes
  whitelisted is released (`X: unblocking (whitelisted)`), and blacklist
  entries matching the whitelist are never blocked (at startup or reload).
  An unreadable blacklist file keeps the current entries. The in-memory
  blacklist set also restores the original's duplicate-append guard
  (`blacklist: X is already blacklisted`). `SIGINT` and `SIGTERM` still
  shut down cleanly; the original exits on `SIGHUP` too.
* **Bounded state and expiring offender history**: the original keeps
  offender records for the entire runtime — escalation and cumulated
  danger never expire, and memory grows without bound under a many-IP
  attack. bloodguard forgets offenders idle for `OFFENDER_TTL` seconds
  (default 7 days; `0` restores the original's never-expire behavior),
  purges stale limbo scores on a timer even when no new attacks arrive
  (the original only purges when the next attack is reported), and caps
  the limbo and offender tables (oldest entries evicted first) so a
  flood of distinct addresses cannot exhaust memory.
* **Monotonic clock for in-memory timers**: block expiry, detection
  windows, escalation and metrics timing run on `std.sys.Clock.now()`
  instead of wall-clock time, so NTP steps or manual clock changes cannot
  extend or shorten active blocks. Wall-clock time remains only in the
  blacklist file's `time|...` field for format interoperability.
* **Asynchronous DNS resolution with a TTL cache**: attacker hostnames are
  resolved by a dedicated worker task (10-minute cache, bounded pending
  queue), so `getaddrinfo` never blocks the event loop — the original
  blocks its parser/blocker process per lookup, stalling everything behind
  a slow or blackholed resolver.
* **O(1) attack database lookups**: `limbo`, `offenders` and `hell` are
  backed by address-to-index maps; the original scans linked lists linearly
  on every reported attack. Retention deadlines are maintained
  incrementally so the purge timer is exact and O(1) to check.
* **Hardened inputs and outputs**: blacklist entries are validated as
  well-formed addresses of the recorded family before reaching firewall
  argv; the Prometheus metrics file is written to a temp name and renamed;
  the line splitter caps newline-less lines at 64 KiB (the original's
  `fgets` splits at 1023 bytes); shutdown wakes source pumps blocked on a
  full log queue instead of deadlocking.
* **Fail-closed privilege drop**: if `SSHGUARD_USER` is set but the drop
  fails (unknown user, `setresuid` refused), bloodguard logs the error,
  cleans up, and exits non-zero instead of continuing to run as root —
  the original only logs a warning and keeps running privileged.
* **Atomic pidfile with stale detection**: the pidfile is created with
  `O_CREAT|O_EXCL` (no check-then-write race between two instances), and a
  stale pidfile left by a dead instance is reclaimed instead of blocking
  startup.
* **Crash-safe blacklist appends**: new blacklist entries are written with
  a single `O_APPEND` write — atomic and O(1) — instead of rewriting the
  whole file in place (which could truncate the blacklist on a crash
  mid-write and cost O(n) per entry).
* **Bounded log queue with backpressure**: the log-message queue is capped
  (65,536 messages), so a log flood or a stalled loop applies backpressure
  to the source pumps instead of growing memory without bound.
* **nftables flush recreates tables** — the original's `fw_flush` deletes and
  re-initializes the tables; bloodguard now does the same (it previously
  only deleted them).
* **Memory safety and lifecycle guarantees by construction**: no manual
  allocator (upstream had an IPv6 token memory leak, issue #20), channels,
  sinks, child processes, and tasks are linear values the compiler forces
  to be consumed; all firewall argv is built as arrays with no shell
  interpolation (the privileged helper shell single-quotes every argument).
* **Single self-contained binary**: no wrapper script, no separate parser /
  blocker / backend processes for the builtin backends, no shell-script
  dependency; the firewall backend runs as a writer task in-process and
  talks to the helper/backend coprocess only in sandboxed/external mode.

Known upstream requests not implemented: JSON structured log input (#33),
OpenSMTPD session-id tracking for modern logs (#24, upstream PR), the
TCP-wrappers refusal signature (#1), and the hosts.allow backend (#30, added
upstream after 2.4.3).

### Attack recognition

SSH (incl. OpenSSH pre-auth banner forms), Dropbear, SSHGuard self-protection,
BIND, UW-IMAP, Dovecot, Cyrus IMAP, CuciPop, exim, Sendmail, Postfix (incl.
postscreen), OpenSMTPD, Courier, FreeBSD ftpd, ProFTPD, Pure-FTPd, vsftpd,
Cockpit, Common Log Format web probes and CMS login brute-force (WordPress,
Joomla, Drupal etc.), pfSense, OpenVPN (incl. port-share), Gitea, MySQL,
MSSQL, and Proxmox VE. All 219 cases of the original parser test corpus pass
verbatim.

## Architecture

Single-process pipeline, structured concurrency:

```
stdin / tail -F / LOGREADER shell command
        │  (pump tasks → LoopMsg.Line → channel)
        ▼
   parse (regex-driven service matchers)
        ▼
   attackdb scoring (limbo → hell + offenders ledger)
        │  (fw protocol lines → channel)
        ▼
   backend writer task ── builtin: batched iptables/ipset/nft/firewalld cmds
                      └── external: verbatim lines to coprocess stdin
   ▲
signalfd watcher task ── LoopMsg.Signal → channel
event loop sleeps until: next log line | signal | earliest block expiry |
                        next metrics flush (no periodic polling)
```

* `ipaddr.blood` — IPv4/IPv6 parsing, scanning, formatting, CIDR masking
* `scan.blood` — syslog banner stripping and flex-style token scanners
* `parse.blood` — the attack grammar, corpus-validated
* `attackdb.blood` — the scoring engine (limbo/hell/offenders model)
* `whitelist.blood` — whitelist matching
* `config.blood` — sshguard.conf + CLI parsing
* `fw.blood` — firewall command generation per backend
* `logsrc.blood` — log-source selection and line splitting
* `dns.blood` — libc `getaddrinfo` via FFI
* `main.blood` — wiring: source pumps, event loop (deadline-driven wakeups,
  LoopMsg channel, signal watcher), fw writer (batch planner execution),
  pidfile, metrics
* `sandbox.blood` — privilege dropping (`SSHGUARD_USER`) via libc FFI

## License

bloodguard is licensed under the [MIT license](LICENSE).

It is an independent rewrite: it contains no original SSHGuard code, but the
attack grammar, log formats, firewall protocol and configuration syntax are
derived from SSHGuard, which is licensed under the OpenBSD license (© its
authors). See [NOTICE](NOTICE) for attribution. Built with the Blood
toolchain, which is MIT licensed.
