package vault

import (
	"chain"
	"chain/banker"
	"fmt"
	"testing"
	"time"
)

// Fixed addresses used by the tests.
const (
	// alice owns every vault created by makeVault.
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	// bob is guardian 1.
	bob = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")

	// carol is guardian 2.
	carol = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")

	// backup is the registered backup address.
	backup = address("g1jep3s8wdqxdh8dqr38c6z33qhrlwzrfu6n25w7")

	// stranger is never a guardian.
	stranger = address("g1ukd3cplh8jfq7prktj7j0y36cf5j3atqf9yah9")
)

// pool holds distinct addresses used to fill the guardian set to its limit.
var pool = []address{
	address("g1036vewy55meppdzpngzsufahr389mldycavect"),
	address("g10ddhfxv47lhyhpj426u57ckxwl0qtrk6c9rs5v"),
	address("g125t352u4pmdrr57emc4pe04y40sknr5ztng5mt"),
	address("g12m7ryva2vsw3twqdtuc9awufwzwtk5al4v4ksd"),
	address("g13dkxh9kxdamjrjcq80hn97frs3lweagvv0uf77"),
	address("g13ek2zz9qurzynzvssyc4sthwppnruhnp0gdz8n"),
	address("g147ah9520z0r6jh9mjr6c75rv6l8aypzvcd3f7d"),
	address("g148tp8xkvvk3l73lmxywpdlsxgdujjlclx7wfyg"),
	address("g149244zfh3qc7zcspttmmpknkzss4esteg6f086"),
	address("g14a0y9a64dugh3l7hneshdxr4w0rfkkww9ls35p"),
	address("g14ch5q26mhx3jk5cxl88t278nper264ces4m8nt"),
	address("g15ge0ae9077eh40erwrn2eq0xw6wupwqthpv34l"),
}

// ---- Test helpers ----

// realmPath is the on-chain path of this package; it must match the module in
// gnomod.toml. It is used to derive the realm address instead of cur.Address(),
// which points at the EOA once SetRealm has run.
const realmPath = "gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault"

// Identity switches must call testing.SetRealm inline: its scope is the calling
// frame, so wrapping it in a helper makes it apply to the wrong frame. It must
// also be repeated after SetOriginSend or SetContext, since both write a zero
// CurrentRealm.

// fresh clears the global state so every test starts from the same baseline.
func fresh() {
	vaults = nil
}

// makeVault creates a 2-of-2 vault (bob, carol) owned by alice, with a 72-hour
// window and backup as the backup address.
//
// Parameters:
//   - cur: Realm context.
//
// Returns:
//   - int: ID of the new vault.
func makeVault(cur realm) int {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))
	return CreateVault(cross(cur), 2, backup, 72*3600, bob, carol)
}

// fund credits amt ugnot to a vault on behalf of alice.
//
// Parameters:
//   - cur: Realm context.
//   - id: Vault identifier.
//   - amt: Amount in ugnot.
func fund(cur realm, id int, amt int64) {
	fundBy(cur, alice, id, amt)
}

// fundBy credits amt ugnot to a vault from a given sender.
//
// The on-chain balance and the transaction envelope must be set together:
// Deposit reads the envelope, while a transfer is checked against the balance.
//
// Parameters:
//   - cur: Realm context.
//   - from: Sender identity.
//   - id: Vault identifier.
//   - amt: Amount in ugnot.
func fundBy(cur realm, from address, id int, amt int64) {
	coins := chain.NewCoins(chain.NewCoin("ugnot", amt))
	testing.IssueCoins(chain.PackageAddress(realmPath), coins)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(from)) // must follow SetOriginSend
	Deposit(cross(cur), id)
}

// realmBalance returns the on-chain balance of the realm address. Every vault
// shares this address, so it is the sum of all vault balances plus any donation
// sent to the realm directly.
//
// Returns:
//   - int64: Balance in ugnot.
func realmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), "ugnot")
}

// advance moves the block time forward by secs seconds. The caller must set the
// identity again afterwards.
//
// Parameters:
//   - secs: Seconds to advance.
func advance(secs int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(secs) * time.Second)
	testing.SetContext(ctx)
}

// expectPanic asserts that r is a panic whose message equals want. A plain
// recover cannot catch a panic across a realm boundary; revive can.
//
// Parameters:
//   - t: Test handle.
//   - r: Value returned by revive.
//   - want: Expected panic message.
func expectPanic(t *testing.T, r interface{}, want string) {
	if r == nil {
		t.Fatalf("expected panic %q, got none", want)
	}
	if got := fmt.Sprintf("%v", r); got != want {
		t.Fatalf("panic = %q, want %q", got, want)
	}
}

// ---- 0. Smoke: create and deposit ----

// TestCreateAndDeposit verifies ownership, initial state and balance accounting.
func TestCreateAndDeposit(cur realm, t *testing.T) {
	id := makeVault(cur)
	if id != 0 {
		t.Fatalf("first vault id = %d, want 0", id)
	}

	v := mustGet(id)
	if v.Owner != alice {
		t.Fatalf("owner = %s, want %s", v.Owner, alice)
	}
	if v.State != ACTIVE {
		t.Fatalf("state = %v, want ACTIVE", v.State)
	}
	if len(v.Guardians) != 2 || v.Threshold != 2 {
		t.Fatalf("guardians = %d threshold = %d, want 2 of 2", len(v.Guardians), v.Threshold)
	}

	fund(cur, id, 100)
	if v.Balance != 100 {
		t.Fatalf("balance = %d, want 100", v.Balance)
	}
}

// ---- 1. Below threshold ----

// TestThresholdNotReached verifies that a single vote cannot execute a recovery
// even after the window has elapsed.
func TestThresholdNotReached(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)

	advance(72*3600 + 1)

	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "threshold not reached")

	v := mustGet(id)
	if v.Owner != alice || v.Balance != 100 || v.State != RECOVERING {
		t.Fatalf("failed Execute mutated state: owner=%s balance=%d state=%v", v.Owner, v.Balance, v.State)
	}
}

// ---- 2. Time lock ----

// TestWindowNotElapsed verifies that a full vote cannot execute before the
// window elapses, with a one-second boundary check.
func TestWindowNotElapsed(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id) // 2 of 2

	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	// One second short of the window: still rejected.
	advance(72*3600 - 1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	// One second later: accepted.
	advance(1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), id)
	if v := mustGet(id); v.Owner != backup {
		t.Fatalf("after the window elapsed owner = %s, want backup %s", v.Owner, backup)
	}
}

// ---- 3. Owner cancellation ----

// TestOwnerCancel verifies that the owner can cancel after a full vote and that
// a cancelled recovery cannot be executed.
func TestOwnerCancel(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	CancelRecovery(cross(cur), id)

	v := mustGet(id)
	if v.State != ACTIVE {
		t.Fatalf("state = %v, want ACTIVE after cancel", v.State)
	}
	if len(v.Votes) != 0 {
		t.Fatalf("votes = %d, want 0 after cancel", len(v.Votes))
	}

	// Votes are gone, so the elapsed window changes nothing.
	advance(72*3600 + 1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "vault not recovering")

	if v.Owner != alice || v.Balance != 100 {
		t.Fatalf("cancel moved funds: owner=%s balance=%d", v.Owner, v.Balance)
	}
}

// ---- 4. Non-guardian vote ----

// TestNonGuardianVote verifies that neither a stranger nor the owner can vote.
func TestNonGuardianVote(cur realm, t *testing.T) {
	id := makeVault(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Vote(cross(cur), id) }), "not a guardian")

	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, revive(func() { Vote(cross(cur), id) }), "not a guardian")

	if n := len(mustGet(id).Votes); n != 0 {
		t.Fatalf("votes = %d, want 0", n)
	}
}

// ---- 5. Duplicate vote ----

// TestDuplicateVote verifies that a second vote from the same guardian is
// rejected and leaves the vote count unchanged.
func TestDuplicateVote(cur realm, t *testing.T) {
	id := makeVault(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)

	expectPanic(t, revive(func() { Vote(cross(cur), id) }), "already voted")

	if n := len(mustGet(id).Votes); n != 1 {
		t.Fatalf("votes = %d, want 1", n)
	}
}

// ---- 6. Frozen configuration ----

// TestMutateWhileRecovering verifies that configuration and withdrawals are
// frozen while a recovery is open.
func TestMutateWhileRecovering(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		name string
		call func()
	}{
		{"SetGuardians", func() { SetGuardians(cross(cur), id, 1, bob) }},
		{"SetBackup", func() { SetBackup(cross(cur), id, stranger) }},
		{"AddGuardian", func() { AddGuardian(cross(cur), id, stranger) }},
		{"Withdraw", func() { Withdraw(cross(cur), id, alice, 1) }},
	}
	for _, c := range cases {
		expectPanic(t, revive(c.call), "vault is not active")
	}

	v := mustGet(id)
	if v.BackupAddr != backup {
		t.Fatalf("backup mutated during recovery: %s", v.BackupAddr)
	}
	if v.Balance != 100 {
		t.Fatalf("balance mutated during recovery: %d", v.Balance)
	}
	if len(v.Guardians) != 2 || v.Threshold != 2 {
		t.Fatalf("guardians mutated during recovery: %d of %d", v.Threshold, len(v.Guardians))
	}
}

// ---- 7. Identity cannot be spoofed ----

// TestSpoofedCaller verifies that authorization depends only on the caller, not
// on address parameters.
func TestSpoofedCaller(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	// bob passes his own address as the recipient, which changes nothing.
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, bob, 100) }), "caller is not the owner")

	// The requestor comes from the caller.
	testing.SetRealm(testing.NewUserRealm(stranger))
	RequestRecovery(cross(cur), id)
	if v := mustGet(id); v.Requestor != stranger {
		t.Fatalf("requestor = %s, want %s", v.Requestor, stranger)
	}

	// Knowing a guardian is not the same as being one.
	testing.SetRealm(testing.NewUserRealm(backup))
	expectPanic(t, revive(func() { Vote(cross(cur), id) }), "not a guardian")
}

// ---- 8. Rejected Execute leaves state untouched ----

// TestFailedExecuteRollsBack verifies that a rejected Execute modifies nothing.
func TestFailedExecuteRollsBack(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	// Full vote but the window has not elapsed.
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	v := mustGet(id)
	if v.Balance != 100 {
		t.Fatalf("balance = %d, want 100", v.Balance)
	}
	if v.Owner != alice {
		t.Fatalf("owner = %s, want %s", v.Owner, alice)
	}
	if v.State != RECOVERING {
		t.Fatalf("state = %v, want RECOVERING", v.State)
	}
	if len(v.Votes) != 2 {
		t.Fatalf("votes = %d, want 2 (votes must survive a rejected Execute)", len(v.Votes))
	}
	if v.RecoveryCount != 0 || v.LastRecoveredAt != 0 {
		t.Fatalf("recovery bookkeeping touched: count=%d at=%d", v.RecoveryCount, v.LastRecoveredAt)
	}
}

// ---- 9. Parameter validation ----

// TestInvalidParams verifies that every constraint is enforced and that a
// rejected CreateVault leaves no vault behind.
func TestInvalidParams(cur realm, t *testing.T) {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))

	w := int64(72 * 3600)
	cases := []struct {
		name string
		call func()
	}{
		{"threshold=0", func() { CreateVault(cross(cur), 0, backup, w, bob) }},
		{"threshold>guardians", func() { CreateVault(cross(cur), 3, backup, w, bob, carol) }},
		{"no guardians", func() { CreateVault(cross(cur), 1, backup, w) }},
		{"duplicate guardian", func() { CreateVault(cross(cur), 2, backup, w, bob, bob) }},
		{"zero guardian", func() { CreateVault(cross(cur), 1, backup, w, address("")) }},
		{"zero backup", func() { CreateVault(cross(cur), 1, address(""), w, bob) }},
		{"window below minimum", func() { CreateVault(cross(cur), 1, backup, 3599, bob) }},
		{"window above maximum", func() { CreateVault(cross(cur), 1, backup, 2592001, bob) }},
		{"too many guardians", func() { CreateVault(cross(cur), 1, backup, w, pool...) }},
	}
	for _, c := range cases {
		if r := revive(c.call); r == nil {
			t.Errorf("%s: expected panic, got none", c.name)
		}
	}

	if n := len(vaults); n != 0 {
		t.Fatalf("rejected CreateVault left %d vaults behind", n)
	}

	// Boundaries must be accepted: 3600 and 2592000 are the range endpoints.
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateVault(cross(cur), 1, backup, 3600, bob)
	CreateVault(cross(cur), 1, backup, 2592000, bob)
	if n := len(vaults); n != 2 {
		t.Fatalf("boundary windows rejected: only %d vaults created", n)
	}
}

// ---- 10. Withdraw owner only ----

// TestWithdrawOwnerOnly verifies every precondition of Withdraw plus a
// successful withdrawal.
func TestWithdrawOwnerOnly(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, bob, 50) }), "caller is not the owner")

	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, alice, 0) }), "amount must be positive")
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, alice, 101) }), "insufficient balance")
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, address(""), 10) }), "recipient must not be zero address")

	// A valid withdrawal succeeds and the balance follows.
	Withdraw(cross(cur), id, stranger, 100)
	if v := mustGet(id); v.Balance != 0 {
		t.Fatalf("balance = %d, want 0 after withdrawing everything", v.Balance)
	}
}

// ---- 11. Ownership handover ----

// TestExecuteHandsOverOwnership verifies ownership, balance, state and the
// configuration reset after a successful recovery.
func TestExecuteHandsOverOwnership(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	advance(72*3600 + 1)

	// Anyone may finalize: use an address unrelated to the vault.
	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), id)

	v := mustGet(id)
	if v.Owner != backup {
		t.Fatalf("owner = %s, want backup %s", v.Owner, backup)
	}
	if v.Balance != 0 {
		t.Fatalf("balance = %d, want 0 after payout", v.Balance)
	}
	if v.State != ACTIVE {
		t.Fatalf("state = %v, want ACTIVE", v.State)
	}
	if len(v.Guardians) != 0 || v.Threshold != 0 {
		t.Fatalf("guardians not cleared: %d of %d", v.Threshold, len(v.Guardians))
	}
	if len(v.Votes) != 0 || v.Requestor != address("") || v.RequestedAt != 0 {
		t.Fatal("recovery residue left behind")
	}
	if v.RecoveryCount != 1 {
		t.Fatalf("recoveryCount = %d, want 1", v.RecoveryCount)
	}
	if v.LastRecoveredAt == 0 {
		t.Fatal("lastRecoveredAt not recorded")
	}
}

// ---- 12. Append guardian owner only ----

// TestAddGuardianOwnerOnly verifies the authorization, duplicate check, size
// limit and that appending never changes the threshold.
func TestAddGuardianOwnerOnly(cur realm, t *testing.T) {
	id := makeVault(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, stranger) }), "caller is not the owner")

	testing.SetRealm(testing.NewUserRealm(alice))
	AddGuardian(cross(cur), id, stranger)
	v := mustGet(id)
	if len(v.Guardians) != 3 {
		t.Fatalf("guardians = %d, want 3", len(v.Guardians))
	}
	if v.Threshold != 2 {
		t.Fatalf("threshold = %d, want 2 (append must not touch it)", v.Threshold)
	}

	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, stranger) }), "already a guardian")
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, address("")) }), "guardian must not be zero address")

	// Fill the set to the limit, then one more must be rejected.
	for i := 0; len(v.Guardians) < MaxGuardians; i++ {
		AddGuardian(cross(cur), id, pool[i])
	}
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, pool[10]) }), "guardian count would exceed 10")

	// The set is frozen during a recovery.
	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, pool[11]) }), "vault is not active")
}

// ---- 13. Balance isolation across vaults ----

// TestBalanceIsolation verifies that vaults sharing the realm address keep
// independent balances: a payout is debited from one vault only, and the funds
// of the other vault remain intact.
func TestBalanceIsolation(cur realm, t *testing.T) {
	fresh()

	// Two vaults with different owners and different guardian sets, which is the
	// only way to tell whether accounting is per vault or per realm address.
	testing.SetRealm(testing.NewUserRealm(alice))
	first := CreateVault(cross(cur), 2, backup, 72*3600, bob, carol)
	testing.SetRealm(testing.NewUserRealm(stranger))
	second := CreateVault(cross(cur), 1, alice, 72*3600, bob)

	fundBy(cur, alice, first, 100)
	fundBy(cur, stranger, second, 300)

	if got := mustGet(first).Balance; got != 100 {
		t.Fatalf("first balance = %d, want 100", got)
	}
	if got := mustGet(second).Balance; got != 300 {
		t.Fatalf("second balance = %d, want 300", got)
	}
	// The realm holds both balances; the vaults must still see only their own.
	if got := realmBalance(); got != 400 {
		t.Fatalf("realm balance = %d, want 400", got)
	}

	// Debiting one vault must not touch the other.
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur), first, alice, 60)
	if got := mustGet(first).Balance; got != 40 {
		t.Fatalf("first balance after withdrawal = %d, want 40", got)
	}
	if got := mustGet(second).Balance; got != 300 {
		t.Fatalf("second balance was touched by a withdrawal from the first vault: %d", got)
	}

	// Ownership is per vault: the owner of one cannot debit the other.
	expectPanic(t, revive(func() { Withdraw(cross(cur), second, alice, 10) }), "caller is not the owner")

	// A payout must move exactly the recovered vault's balance, not the aggregate
	// held at the realm address.
	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), second)
	Vote(cross(cur), second)

	advance(72*3600 + 1)

	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), second)

	if got := mustGet(second).Balance; got != 0 {
		t.Fatalf("recovered vault balance = %d, want 0", got)
	}
	if got := mustGet(first).Balance; got != 40 {
		t.Fatalf("first balance after the second vault recovered = %d, want 40", got)
	}
	if got := realmBalance(); got != 40 {
		t.Fatalf("realm balance after payout = %d, want 40 (only the first vault's share)", got)
	}
	if v := mustGet(first); v.Owner != alice || v.State != ACTIVE {
		t.Fatalf("first vault affected by recovery of the second: owner=%s state=%v", v.Owner, v.State)
	}
}

// ---- 14. Second recovery round ----

// TestSecondRecovery verifies that a vault whose recovery has already executed
// can be reconfigured by its new owner and recovered again, with the recovery
// counter advancing and no residue from the first round.
func TestSecondRecovery(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	// First round: recovery completes and moves the ownership to backup.
	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	advance(72*3600 + 1)

	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), id)

	v := mustGet(id)
	if v.Owner != backup {
		t.Fatalf("owner after the first recovery = %s, want backup %s", v.Owner, backup)
	}
	if v.RecoveryCount != 1 {
		t.Fatalf("recoveryCount = %d, want 1", v.RecoveryCount)
	}
	firstRecoveredAt := v.LastRecoveredAt
	if firstRecoveredAt == 0 {
		t.Fatal("lastRecoveredAt not recorded after the first recovery")
	}

	// The new owner reconfigures the vault: a different guardian set, a different
	// threshold and a different destination.
	testing.SetRealm(testing.NewUserRealm(backup))
	SetGuardians(cross(cur), id, 2, bob, carol, stranger)
	SetBackup(cross(cur), id, alice)
	fundBy(cur, backup, id, 200)

	if v := mustGet(id); v.Balance != 200 || v.Threshold != 2 || len(v.Guardians) != 3 {
		t.Fatalf("reconfiguration failed: balance=%d threshold=%d guardians=%d", v.Balance, v.Threshold, len(v.Guardians))
	}

	// Second round: stranger votes because the new set includes him, while carol
	// does not — a vote from the old configuration alone must not be enough.
	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Vote(cross(cur), id)

	// One second short of the window: still rejected.
	advance(72*3600 - 1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	advance(1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), id)

	v = mustGet(id)
	if v.Owner != alice {
		t.Fatalf("owner after the second recovery = %s, want alice %s", v.Owner, alice)
	}
	if v.Balance != 0 {
		t.Fatalf("balance after the second recovery = %d, want 0", v.Balance)
	}
	if v.RecoveryCount != 2 {
		t.Fatalf("recoveryCount = %d, want 2", v.RecoveryCount)
	}
	if v.LastRecoveredAt <= firstRecoveredAt {
		t.Fatalf("lastRecoveredAt = %d, must be later than %d", v.LastRecoveredAt, firstRecoveredAt)
	}
	if v.State != ACTIVE || len(v.Guardians) != 0 || v.Threshold != 0 {
		t.Fatalf("vault not reset after the second recovery: state=%v threshold=%d guardians=%d", v.State, v.Threshold, len(v.Guardians))
	}
	if len(v.Votes) != 0 || v.Requestor != address("") || v.RequestedAt != 0 {
		t.Fatal("recovery residue left behind after the second recovery")
	}
}
