# GuardianVault

> **Status: English submission draft.** The Chinese working version in
> `README.md` is authoritative during development. At submission time this file
> becomes `README.md` and the Chinese version is archived as `README.zh-CN.md`.
> Keep both in sync after any design change.

**A social-recovery vault for Gno.land.** Register a set of guardians and one
pre-committed backup address. If you lose your key, your guardians can move the
funds — but only to that backup address, only after a public countdown has
elapsed (2 hours in this demo; 24–72 hours is the recommendation on mainnet —
see §3), and only if you do not veto it first.

---

## 1. The problem

A self-custody wallet has one failure mode with no recovery path: losing the key.
Existing answers are all bad in different ways.

| Approach | Failure mode |
|---|---|
| Write the seed phrase down | Physical theft, fire, loss. And it is a single point of failure, not a redundancy. |
| Custodial exchange | You no longer self-custody. The custodian is the new single point of failure. |
| Multisig | Protects against *theft*, not against *loss*. If you hold one of N keys and lose it, the remaining keys are usually not enough by design. |

Multisig and social recovery are two halves of the same problem. Multisig stops
someone taking your money. Social recovery gets your money back after you lose
access to it. This project builds the second half.

The trust requirement is asymmetric, and that is what makes it tractable: the
guardians must be able to *help you*, and must be structurally unable to *rob you*.

**Scope: this protocol handles "locked out", not "robbed".** The target scenario
is an owner who has lost or can no longer access the key, in which case nobody
else holds it. A stolen key is a different adversary model and is explicitly out
of scope — see §6.1 for the reasoning and the consequences. Keeping those two
apart is the precondition for the single-track state machine below.

---

## 2. Trust model

Three roles, three different powers.

| Role | Can do | Cannot do |
|---|---|---|
| **Stranger** | Open a recovery request, starting a public countdown | Move a single coin |
| **Guardian** | Vote to move funds, once the owner is unresponsive | Choose the destination. Redirect funds anywhere else. Override the owner's veto |
| **Owner** | Veto any recovery with one transaction | — (the owner is the highest authority) |

Four layers, each blocking a different attack:

| Layer | Mechanism | Blocks |
|---|---|---|
| 1. Destination is closed | Recovery can only pay `BackupAddr`, fixed at registration, immutable while recovering | Colluding guardians paying themselves |
| 2. Owner veto | `CancelRecovery` works at any moment inside the window | A malicious recovery while the key is still in hand |
| 3. Threshold **and** timelock | Needs M votes **and** an expired window | A single rogue guardian; a racing execution |
| 4. Fully public | Requests, votes, vetoes are all on-chain state | Deniability after the fact |

**The load-bearing decision is layer 1.** If the destination were chosen at
recovery time, N colluding guardians could drain the vault in one transaction.
By fixing the destination at registration, the worst case collapses to: *the
funds move to an address the owner chose, and which any observer can see was
chosen in advance.* That is a bounded, auditable outcome rather than an open
one.

---

## 3. Public API

All state-changing functions are crossing functions (`cur realm`). The caller
identity is **always** derived from `cur.Previous().Address()`. **No function
accepts an address as a way of identifying the caller** — only as data.

| Function | Caller | Effect | Constraints |
|---|---|---|---|
| `CreateVault(cur, threshold int, backup address, windowSecs int64, guardians ...address) int` | anyone | Create a vault; caller becomes owner | `1 <= threshold <= len(guardians)` (`threshold = 1` means single point of trust; not blocked); `1 <= len(guardians) <= 10`; no duplicate guardian; `backup` non-zero; `3600 <= windowSecs <= 2592000` |
| `Deposit(cur, id int)` | anyone | Credit `ugnot` to the vault | Credits only the amount actually attached to the call |
| `Withdraw(cur, id int, to address, amount int64)` | owner only | Send `ugnot` out of the vault | `ACTIVE` only; `amount > 0`; `amount <= Balance` |
| `AddGuardian(cur, id int, guardian address)` | owner only | Append one guardian; threshold unchanged | `ACTIVE` only; non-zero address not already listed; count stays <= 10 |
| `SetGuardians(cur, id int, threshold int, guardians ...address)` | owner only | Replace guardian set and threshold | `ACTIVE` only; same validation as `CreateVault` |
| `SetBackup(cur, id int, a address)` | owner only | Replace backup address | `ACTIVE` only; non-zero |
| `RequestRecovery(cur, id int)` | anyone | Open the recovery window, clear votes | `ACTIVE` only |
| `Vote(cur, id int)` | guardian only | Add one vote | `RECOVERING` only; caller in guardian set; one vote per guardian; rejected once `len(Votes) >= Threshold` |
| `CancelRecovery(cur, id int)` | owner only | Veto, reset to `ACTIVE`, clear votes | `RECOVERING` only; always allowed |
| `Execute(cur, id int)` | anyone | Pay `Balance` to `BackupAddr`, hand ownership to `BackupAddr` | `RECOVERING`; `len(Votes) >= Threshold`; `now >= RequestedAt + WindowSecs` |

`Execute` being callable by anyone is deliberate and adds no authority: the
destination is already fixed, the threshold and window are already satisfied,
and the owner has already declined to veto. Without it, a guardian who has
already voted would have to submit a second transaction just to finish the job.

**Why `guardians` is variadic and must come last.** This is not a style
preference. `MsgCall` argument conversion only accepts primitive types and
`[]byte`; a `[]address` parameter fails outright with `unexpected slice type in
contract arg`. A function written that way is correct on-chain but cannot be
called by users through `gnokey` or gnoweb at all. As a variadic parameter,
repeated `-args` map directly onto the list:

```
gnokey maketx call <key> \
  -pkgpath gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault -func CreateVault \
  -args 2 -args <backup-address> -args 7200 \
  -args <guardian-1> -args <guardian-2> -args <guardian-3>
```

Reads as: threshold 2, backup address, 2-hour window (7200 seconds), three
guardians.

**Why the window is 2 hours here, not 72.** This changed on 2026-11-27; the
earlier text presented 72 hours as the default. Nothing in the code changed —
the window has always been a per-vault parameter (`3600 <= windowSecs <=
2592000`) and the protocol defines no default value — what changed is the
recommended value and the demo configuration:

- **On a testnet the parameter exists to make the whole flow observable, not to
  protect real funds.** The flow ends in `Execute`, which cannot run before the
  window elapses. onyx rejects forged timestamps, so the wait is real: with 72
  hours, nobody reviewing the project sees the handover in their session, and
  the demo video cannot be recorded.
- **The floor is one hour (D2); 2 hours keeps one step of margin.** Setting the
  window at the floor puts the recording on a boundary — one retry or one late
  block and the request has to be reopened, which costs another hour.
- **Mainnet should still use 24–72 hours.** The window exists to give an owner
  who still holds the key time to react, and an owner may be asleep, travelling
  or offline. Two hours is only enough when someone is watching the demo; do not
  carry it into a mainnet configuration.
- **No constraint was touched.** The range, the state machine and the
  `Execute` precondition are unchanged, and a vault's window is fixed at creation
  (§3, "deliberately omitted"), so vaults already on chain keep the 72-hour
  window they were created with.

**Why `threshold` is a parameter, not a formula over the guardian count.** The
three usual formulas — strict majority, `2/3`, `n-1` — all evaluate to 2 when
n=3, which is exactly the configuration people actually use (2-of-3). So the
formula buys nothing where it matters. It differs only at the edges: at n=2 a
strict majority requires a unanimous vote, so one guardian going dark bricks
the vault permanently; at n=5, `2/3 = 4` makes recovery practically unusable.
Whether the threshold should lean toward collusion resistance or toward never
getting stuck depends on who the guardians are — family, colleagues, a hardware
wallet — and only the owner can judge that. The contract guarantees just two
things: the range is valid, and the threshold cannot be changed independently of
the roster (there is no `SetThreshold`; both are submitted in one call).

The cost is stated plainly: with `threshold = 1` and more than one guardian, the
remaining guardians are redundant — a single guardian can request and vote
alone, and only `CancelRecovery` during the window can stop it. That is single
point of trust. We do not recommend it as a default, but we do not forbid it
either: a deliberate `1-of-3` backdoor is a legitimate configuration. See
`OPEN-QUESTIONS.md` D8.

**Why adding a guardian has its own entry point, and removing one does not.**
Adding is the common operation: family and friends' addresses arrive one at a
time, while `SetGuardians` demands the entire roster at once — adding a fourth
guardian would mean re-typing all four addresses, and one typo is a permanent
configuration error. Adding is also safe to do alone: it only grows N while M
stays put, so `threshold <= N` still holds, and it can only make a quorum easier
to reach, never harder. Removal is the opposite: dropping N below M is a
permanent deadlock, so it must be submitted together with a new threshold and
therefore only goes through `SetGuardians`. One known side effect: a unanimous
`M == N` setup silently becomes "tolerates one absence" after an addition. That
is the direct result of the transaction the owner signed; the docs can only make
the semantics explicit.
Variadic parameters must be last, which is why the guardian list sits at the
end. Verified against a live local chain; see `OPEN-QUESTIONS.md` F12 / F13.

### Deliberate omissions

Each of these was considered and left out of v1. They are scope decisions, not
oversights.

- **GRC20 tokens.** Doubles the state surface and the test matrix. `ugnot` only
  in v1.
- **Ownership transfer.** The owner can migrate by recovering to a new address.
  A separate `TransferOwnership` is a second way to do the same thing.
- **Delayed guardian rotation.** If the owner key is stolen, the thief can
  rotate guardians and the backup address immediately. A 24-hour delay would
  mitigate this but adds a second timelock and a second state axis. See §6 for
  the explicit statement of this boundary.
- **Extendable windows.** A fixed window keeps the state machine single-track.
  See §7 for the open question.

---

## 4. State machine

```
                        RequestRecovery (anyone)
     ┌───────────┐ ─────────────────────────────────► ┌─────────────┐
     │  ACTIVE   │                                     │ RECOVERING  │
     └───────────┘ ◄───────────────────────────────── └─────────────┘
          ▲            CancelRecovery (owner only)            │
          │                                                   │
          │        Execute (anyone; M votes + window expired)  │
          └───────────────────────────────────────────────────┘
                funds → BackupAddr, ownership → BackupAddr,
                guardians cleared, votes cleared, Balance 0
```

**ACTIVE** — normal operation. Owner may deposit, withdraw, rotate guardians,
rotate the backup address. `RequestRecovery` is the only exit.

**RECOVERING** — records `Requestor` and `RequestedAt`, clears `Votes`. The
owner may still veto and may still deposit. Guardian set, threshold, and backup
address are all **frozen** — a recovery cannot rewrite its own rules midway.

Executable condition is the conjunction, never either side alone:

```
len(Votes) >= Threshold  AND  now >= RequestedAt + WindowSecs
```

Because the guardian set is frozen for the entire window, "enough votes but the
roster changed underneath" is not a reachable state. That is what makes the
machine provable by inspection rather than by argument.

---

## 5. Data model

```gno
// Vault is /r/-declared and never returned by pointer across a public boundary.
type Vault struct {
    ID           int
    Owner        address    // sole holder of the veto, and of the withdrawal right
    BackupAddr   address    // the only possible recovery destination
    Guardians    []address  // owner-managed, frozen while recovering
    Threshold    int        // M
    WindowSecs   int64      // window length, owner-set at creation (no default; 2h in the demo)
    Balance      int64      // ugnot credited by Deposit, debited by Withdraw/Execute

    State        VaultState // ACTIVE | RECOVERING
    Requestor    address    // display only; carries no authority
    RequestedAt  int64      // window start
    Votes        []address  // deduplicated

    RecoveryCount int       // completed recoveries
    LastRecoveredAt int64   // 0 if never
}
```

`Balance` is an internal `int64` ledger rather than a token handle. Storing
realm values inside a struct or a package-level variable is prohibited, and
handing out pointers to mutable internal state is prohibited. The vault tracks
its own books and never exports a pointer to them.

---

## 6. Scope — what this protocol does and does not address

### 6.1 Problem domain: this handles "locked out", not "robbed"

GuardianVault addresses one failure: **the key is lost or inaccessible** — never
written down, disk failed, forgotten, device destroyed. What all of these have in
common is that **there is no adversary**. Nobody else holds the key. You simply
cannot get in.

Making that explicit determines the direction of the whole design:

| Failure | Adversary | In scope |
|---|---|---|
| Key lost / forgotten / device destroyed | None | **Yes — this is the only target scenario** |
| Key stolen / owner coerced | Yes, and it already holds owner authority | No — explicitly out of scope |
| Guardians colluding | Yes | Yes — blocked by layer 1, the fixed destination |

Excluding "stolen" is not evasion. It is unsolvable on-chain: ownership is
defined by key possession, so whoever holds the key *is* the owner. Any on-chain
recovery scheme claiming to defend against owner key compromise either smuggled
in a custodian or relies on an off-chain trust assumption.

Admitting this is more honest than pretending to cover it, and it spares the
design from paying complexity for an unsolvable problem — which is precisely why
this protocol keeps a single state axis and declines delayed guardian rotation.

### 6.2 Known boundaries

| Scenario | Outcome | Note |
|---|---|---|
| **Key lost, no device at hand** | No veto is possible; recovery executes on the guardian vote | This is the intent: funds return to the backup address the owner registered in advance |
| **Backup address also lost** | Recovery pays into an address nobody controls; unrecoverable by construction | Guardians are redundancy for the *owner* key, not for the backup key — store them separately |
| **Guardians collude** | Can only pay the pre-committed `BackupAddr`, and anyone can see when that address was registered | Collusion buys a transfer to an address they do not control |
| **Guardians go silent** | Recovery fails; funds stay put | Silence is safe: not voting blocks recovery but cannot steal |
| **Guardian set too small** | 1-of-1 has no redundancy | Floor is 1 for liveness; README and UI both recommend 2-of-3 |
| **Key stolen / owner coerced** | The adversary *is* the owner: can rotate guardians, rotate the backup address, withdraw | Out of scope — see §6.1 |

---

## 7. Anti-attack test matrix

This is the technical-quality evidence. Each test asserts that a specific
attack path panics, or that a legitimate path succeeds.

All 14 below are implemented in `guardianvault_test.gno`; run `gno test -v` to
see them one by one.

| # | Test | Asserts | Attack neutralised |
|---|---|---|---|
| 1 | `TestThresholdNotReached` | With M=2 and 1 vote, `Execute` panics | One guardian acts alone |
| 2 | `TestWindowNotElapsed` | With votes at M but window open, `Execute` panics | Racing the timelock |
| 3 | `TestOwnerCancel` | After M votes, owner cancels; `Execute` panics; votes are zero | Malicious recovery while the key is in hand |
| 4 | `TestNonGuardianVote` | Outsider `Vote` panics | Vote stuffing |
| 5 | `TestDuplicateVote` | Second vote by the same guardian panics | Padding the count |
| 6 | `TestMutateWhileRecovering` | `SetGuardians` / `SetBackup` panic while `RECOVERING` | Rewriting rules mid-recovery |
| 7 | `TestSpoofedCaller` | No entry point takes a caller address; identity comes from `cur.Previous()` | Impersonating a guardian |
| 8 | `TestFailedExecuteRollsBack` | A panicking `Execute` leaves state and balance intact | Half-applied transfers |

Additional tests beyond the original eight:

| # | Test | Asserts |
|---|---|---|
| 9 | `TestInvalidParams` | `threshold=0`, `threshold>len(guardians)`, duplicate guardian, zero `backup`, `windowSecs` below floor all panic |
| 10 | `TestWithdrawOwnerOnly` | Non-owner `Withdraw` panics; over-balance `Withdraw` panics |
| 11 | `TestExecuteHandsOverOwnership` | After a successful `Execute`, `Owner == BackupAddr`, `Balance == 0`, state is `ACTIVE`, guardians cleared |
| 12 | `TestAddGuardianOwnerOnly` | Non-owner append panics; duplicate address panics; append while `RECOVERING` panics; `Threshold` unchanged and guardian count +1 |
| 13 | `TestBalanceIsolation` | Two vaults keep independent balances; a withdrawal from A leaves B untouched; recovering B pays only B's balance (realm total 400 → pays 300 → holds 40) |
| 14 | `TestSecondRecovery` | After the first recovery the new owner reconfigures the set and the backup address, and a second recovery succeeds: `RecoveryCount == 2`, the window boundary still holds, no residue from the previous round |

Tests 13 and 14 target a different class of risk than "one vault gets attacked".
**Every vault shares the same realm address**, so the chain holds a single
aggregate balance: if the accounting were written against that aggregate, vault A
could pay out vault B's funds — and each of the first 12 tests creates only one
vault, so none of them would fail. Test 14 checks that a vault stays usable after
a recovery; if the reset left it unusable, the protocol would work exactly once
per user, and a second lost key would mean permanent loss.

Tests 9 and 11 cover the two defects found while writing this document: an
unvalidated `windowSecs` can silently disable the timelock, and a duplicate
guardian entry can make a threshold unreachable, permanently deadlocking the
vault.

---

## 8. Render

gnoweb renders Markdown directly, so the vault has a UI with no frontend. Both
screens below are real output from the deployed realm.

**Index** (`Render("")`) answers "how many vaults, what state is each in, how long
until the open recovery expires":

```
## Vaults

**2 vaults** · 2.5 GNOT locked · 1 recovering

| Vault | Owner | Balance | State | Recovery |
| --- | --- | --- | --- | --- |
| [#0](/r/g1rq…/vault:0) | `g1rq2w5m…xqx0` | 2 GNOT | Active | — |
| [#1](/r/g1rq…/vault:1) | `g1rq2w5m…xqx0` | 0.5 GNOT | Recovering | 1 of 2 votes · 59m left |
```

**Detail** (`Render("<id>")`) answers "who opened the recovery, how many votes are
in, how many are missing, can I execute it":

```
# Vault #1

**Recovering.** A recovery is open: 1 of 2 votes, 59m 39s left.

## Recovery in progress

**1 more vote needed** to reach the threshold of 2.

| Field | Value |
| --- | --- |
| Requested by | `g1ukd3cp…yah9` |
| Votes | 1 of 2 required |
| Window | **59m 39s left** · ends 2026-11-27 16:19 UTC |

## What you can do

| If you are | You can |
| --- | --- |
| the owner | `CancelRecovery` — veto it and reset the votes |
| a guardian who has not voted | `Vote` |
| anyone | `Execute` once the threshold is met and the window has elapsed |
| — | no withdrawals, no configuration changes until this ends |
```

Four concrete decisions:

| Decision | Reason |
|---|---|
| Balance shown in both units (`0.5 GNOT (500,000 ugnot)`) | One is the human unit, the other is the exact on-chain figure; a reviewer should not have to do arithmetic |
| Countdown precision follows distance (`2d 3h` / `59m 39s`) plus the absolute expiry | This line is the only thing a user checks to decide whether they still have time to veto; a fixed precision prints noise like `0h 59m` |
| State labels `Active` / `Recovering` / `Unprotected` | The third means "already recovered, guardians cleared" so `threshold 0 of 0` is never shown to a user |
| "What you can do" lists roles instead of deciding for the viewer | `Render` receives no caller identity, so listing by role is the only honest form |

The public countdown is the product, not a detail. Anyone with a browser can see
that a recovery is in progress. An owner who has lost a key but still has any
connected device can notice and veto.

---

## 9. Status

**Deployed to the onyx-1 testnet and publicly reachable.**

| Item | Value |
|---|---|
| Realm path | `gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault` |
| Browser | <https://onyx.testnets.gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault> |
| On-chain code version | `0.2.0` (every rendered page footer shows `Live code:`, so it can be matched against a commit) |
| First deployment | 2026-11-27, block 1451853, activated after gpao approval |
| Demo data on chain | Vault #0 (2 of 3, 72 hours, 2 GNOT), #1 (2 of 2, 1 hour, 0.5 GNOT, **recovery in progress**) and #2 (2 of 3, **2 hours**, 0.2 GNOT, the recommended value from §3) |

Code status:

- All 10 crossing functions from §3 are implemented, together with the state
  machine in §4 and the invariants in §5.
- Verified on the **real onyx-1 chain**: vault creation, deposit, withdrawal
  (funds actually leave the realm and land at the destination), adding a
  guardian; plus non-owner configuration changes, duplicate guardians, guardian
  changes during recovery, over-withdrawal, double voting, non-guardian voting,
  and executing before the window elapses — each panics exactly as specified.
- The full recovery path (request → threshold met → window elapsed → handover)
  cannot be accelerated on a live chain: the minimum window is one hour and the
  testnet does not accept forged timestamps. It is verified in unit tests by
  advancing block time with `testing.SetContext`, rather than by waiting.
- All 14 cases from §7 ship as `_test.gno` code, plus a smoke test — 15 in
  total, each visible via `gno test -v`.
- **Mutation-tested**: removing the duplicate-vote check in `Vote`, the window
  check in `Execute`, or the recovery counter, and paying a payout from the wrong
  vault, each makes tests fail immediately (`TestDuplicateVote`,
  `TestWindowNotElapsed`, `TestFailedExecuteRollsBack`, `TestExecuteHandsOverOwnership`,
  `TestBalanceIsolation`, `TestSecondRecovery`), and restoring them turns the
  suite green again. The tests check behaviour rather than restating the
  implementation.
- Both views in §8 were checked on the real gnoweb: tables, headings and code
  spans render correctly, and the index links point at `/r/<addr>/vault:<id>`
  and return 200.

**A redeploy resets the realm state.** The replacement path re-runs the
fresh-package branch of `AddPackage`, which orphans the previous realm objects
(`keeper_inert.go`: "orphans B's realm objects"), so globals go back to their zero
values. Measured twice; `vaults` was empty after each redeploy. Consequences:

- Demo data must be created **after the final deploy**, otherwise the page is
  empty;
- ugnot deposited before a redeploy stays at the realm address, but no vault in
  the new code points at it, so it becomes unreachable. That is the inherent cost
  of the `private` redeploy right, and the reason this project treats it as a
  development-time mechanism to be abandoned at submission.

## 10. Development and deployment

Inside WSL (toolchain `gno v1.8.0`, the same version `onyx-1` runs):

```sh
gno fmt -w .
gno lint ./...
gno test ./...
gnodev .          # http://localhost:8888
```

Deployment to onyx-1 is a one-liner, not a hand-assembled command:

```sh
sh scripts/deploy.sh --dry-run   # simulate only, no broadcast
sh scripts/deploy.sh             # first deployment
sh scripts/deploy.sh --update    # overwrite the existing package, same URL
```

The five constraints below were **established by actually running against the
chain**, not by reading docs. Violating any of them is rejected, and the error
messages do not make the cause obvious:

1. **The package path must be `gno.land/r/<your own address>/<name>`.** onyx
   has enforced the `r/sys/names` check since genesis; public prefixes such as
   `gno.land/r/dev/...` are always rejected.
2. **The package name must equal the last path segment.** Path `vault` means
   `package vault`; otherwise `gno lint` refuses the source outright.
3. **`gnomod.toml` needs `private = true` to allow in-place updates.** There is
   no `updatepkg` subcommand; the redeploy guard in `sdk/vm/keeper.go:894` only
   waives the already-exists refusal for private packages, so a public package is
   frozen the moment it lands. `private` only governs *who may redeploy*, bound
   to the deployer's address: it restricts neither who may call the realm nor who
   may read its source.
4. **A submitted package is inert until gpao approves it.** Measured at 25–60
   seconds. While approval is pending the previous version keeps serving, so an
   update causes no downtime. This is also why deployment was pulled forward to
   W3: it depends on an external process and must not be left until the last day.
5. **A redeploy resets the realm state; it is not a hot swap.** The replacement
   path re-runs the fresh-package branch of `AddPackage`, which orphans the
   previous realm objects (`keeper_inert.go`: `orphans B's realm objects`) and
   leaves globals at their zero values. The order must therefore be "deploy
   first, then create demo data"; the other way round yields an empty page while
   the ugnot stays at the realm address with nothing able to reach it.

One more trap worth naming: `addpkg` collects its source directory with **no
filter for `_test.gno`** (`gnovm/pkg/gnolang/mempackage.go:744` literally reads
`// include all files.`). Pointing it at the repository root uploads the test
files too and pays storage deposit for them. `deploy.sh` copies out a staging
directory containing only `gnomod.toml` and the production `.gno` files first.
