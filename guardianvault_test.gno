package vault

import (
	"chain"
	"fmt"
	"testing"
	"time"
)

// 测试用固定地址，取自官方示例与本机开发密钥。
const (
	alice    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // 金库主人
	bob      = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx") // 守护人 1
	carol    = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5") // 守护人 2
	backup   = address("g1jep3s8wdqxdh8dqr38c6z33qhrlwzrfu6n25w7") // 备用地址
	stranger = address("g1ukd3cplh8jfq7prktj7j0y36cf5j3atqf9yah9") // 名单外地址
)

// pool 是若干互不相同的地址，用于凑满守护人上限。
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

// ---- 测试脚手架 ----

// realmPath 是本包的链上路径，须与 gnomod.toml 的 module 一致。
// 用它派生 realm 地址，而非 cur.Address()：后者在 SetRealm 之后指向 EOA。
const realmPath = "gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault"

// 身份切换必须内联调用 testing.SetRealm：它的作用域是调用帧，包成 helper 会
// 落到调用方帧而失效。调用过 SetOriginSend / SetContext 之后也须重新 SetRealm，
// 因为它们会把 CurrentRealm 写成零值。

// fresh 清空全局状态，让每条测试从同一基线开始。
func fresh() {
	vaults = nil
}

// makeVault 以 alice 身份建一个 2-of-2（bob、carol）金库，窗口 72 小时，
// 备用地址为 backup，返回其 ID。
func makeVault(cur realm) int {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))
	return CreateVault(cross(cur), 2, backup, 72*3600, bob, carol)
}

// fund 以 alice 直接调用形式向金库存入 amt ugnot。
//
// 链上余额与交易信封须同时设置：Deposit 读信封，转账时 banker 校验真实余额。
func fund(cur realm, id int, amt int64) {
	coins := chain.NewCoins(chain.NewCoin("ugnot", amt))
	testing.IssueCoins(chain.PackageAddress(realmPath), coins)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(alice)) // 必须排在 SetOriginSend 之后
	Deposit(cross(cur), id)
}

// advance 把区块时间向前推进 secs 秒。调用后需重新 SetRealm。
func advance(secs int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(secs) * time.Second)
	testing.SetContext(ctx)
}

// expectPanic 断言 revive 捕获的 panic 文案等于 want。
// 跨 realm 的 panic 无法用 recover 捕获，必须用 revive。
func expectPanic(t *testing.T, r interface{}, want string) {
	if r == nil {
		t.Fatalf("expected panic %q, got none", want)
	}
	if got := fmt.Sprintf("%v", r); got != want {
		t.Fatalf("panic = %q, want %q", got, want)
	}
}

// ---- 0. 冒烟：建库 + 存款 ----

// TestCreateAndDeposit 验证建库归属、初始状态与存款记账。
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

// ---- 1. 票数不足不能执行 ----

// TestThresholdNotReached 验证只有 1 票时，即使窗口早已过去也不能执行。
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

// ---- 2. 时间锁：窗口未满不能执行 ----

// TestWindowNotElapsed 验证满票也不能在窗口内执行，边界精确到 1 秒。
func TestWindowNotElapsed(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id) // 2/2 满票

	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	// 差 1 秒到期：仍须拒绝
	advance(72*3600 - 1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "recovery window has not elapsed")

	// 再推 1 秒：放行
	advance(1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Execute(cross(cur), id)
	if v := mustGet(id); v.Owner != backup {
		t.Fatalf("after the window elapsed owner = %s, want backup %s", v.Owner, backup)
	}
}

// ---- 3. owner 否决 ----

// TestOwnerCancel 验证满票之后 owner 仍能否决，且否决后无法执行。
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

	// 票已清空，窗口过了也执行不了
	advance(72*3600 + 1)
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "vault not recovering")

	if v.Owner != alice || v.Balance != 100 {
		t.Fatalf("cancel moved funds: owner=%s balance=%d", v.Owner, v.Balance)
	}
}

// ---- 4. 名单外的人不能投票 ----

// TestNonGuardianVote 验证名单外地址与 owner 本人均不能投票。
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

// ---- 5. 同一守护人不能重复投票 ----

// TestDuplicateVote 验证同一守护人第二次投票被拒绝，票数不变。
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

// ---- 6. 恢复期间不能改规则 ----

// TestMutateWhileRecovering 验证 RECOVERING 期间配置与资金出口全部冻结。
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

// ---- 7. 身份不可伪造 ----

// TestSpoofedCaller 验证鉴权只依赖调用者身份，地址参数不影响判定。
func TestSpoofedCaller(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	// ① bob 冒充 owner：Withdraw 的 to 参数填自己毫无用处
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, bob, 100) }), "caller is not the owner")

	// ② 发起者身份来自调用者
	testing.SetRealm(testing.NewUserRealm(stranger))
	RequestRecovery(cross(cur), id)
	if v := mustGet(id); v.Requestor != stranger {
		t.Fatalf("requestor = %s, want %s", v.Requestor, stranger)
	}

	// ③ 名单外地址投票，不因它「认识」某个守护人而放行
	testing.SetRealm(testing.NewUserRealm(backup))
	expectPanic(t, revive(func() { Vote(cross(cur), id) }), "not a guardian")
}

// ---- 8. 失败的 Execute 不改变状态 ----

// TestFailedExecuteRollsBack 验证 Execute 被拒时不修改任何状态。
func TestFailedExecuteRollsBack(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	// 满票但窗口未到 → 拒绝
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

// ---- 9. 参数校验 ----

// TestInvalidParams 验证接口表中每条约束都被拒绝，且失败后不留状态。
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

	// 边界值必须放行：3600 与 2592000 恰好是区间端点
	testing.SetRealm(testing.NewUserRealm(alice))
	CreateVault(cross(cur), 1, backup, 3600, bob)
	CreateVault(cross(cur), 1, backup, 2592000, bob)
	if n := len(vaults); n != 2 {
		t.Fatalf("boundary windows rejected: only %d vaults created", n)
	}
}

// ---- 10. 取款仅 owner ----

// TestWithdrawOwnerOnly 验证 Withdraw 的每条前置条件与正常取款。
func TestWithdrawOwnerOnly(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, bob, 50) }), "caller is not the owner")

	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, alice, 0) }), "amount must be positive")
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, alice, 101) }), "insufficient balance")
	expectPanic(t, revive(func() { Withdraw(cross(cur), id, address(""), 10) }), "recipient must not be zero address")

	// 合法的取款必须真的成功，且余额同步扣减
	Withdraw(cross(cur), id, stranger, 100)
	if v := mustGet(id); v.Balance != 0 {
		t.Fatalf("balance = %d, want 0 after withdrawing everything", v.Balance)
	}
}

// ---- 11. 执行成功后所有权移交 ----

// TestExecuteHandsOverOwnership 验证恢复成功后归属、余额、状态与配置重置。
func TestExecuteHandsOverOwnership(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id)

	advance(72*3600 + 1)

	// 任何人可收尾：这里用一个与被恢复者毫无关系的地址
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

// ---- 12. 追加守护人仅 owner ----

// TestAddGuardianOwnerOnly 验证 AddGuardian 的鉴权、去重、上限与阈值不变。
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

	// 加到上限，再加一个必须被拒
	for i := 0; len(v.Guardians) < MaxGuardians; i++ {
		AddGuardian(cross(cur), id, pool[i])
	}
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, pool[10]) }), "guardian count would exceed 10")

	// 恢复期间名单冻结
	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, revive(func() { AddGuardian(cross(cur), id, pool[11]) }), "vault is not active")
}
