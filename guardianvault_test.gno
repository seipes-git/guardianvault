package vault

import (
	"chain"
	"fmt"
	"testing"
	"time"
)

// 测试用固定地址，全部取自官方示例或本机开发密钥，可确定性复现。
const (
	alice    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // 金库主人
	bob      = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx") // 守护人 1
	carol    = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5") // 守护人 2
	backup   = address("g1jep3s8wdqxdh8dqr38c6z33qhrlwzrfu6n25w7") // 备用地址（本机 devbackup）
	stranger = address("g1ukd3cplh8jfq7prktj7j0y36cf5j3atqf9yah9") // 名单外的人（本机 devg1）
)

// pool 是一批互不相同的地址，用于「守护人上限」这类需要凑数的场景。
// 全部来自官方仓库示例，非凭空构造，避免 bech32 校验失败。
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

// realmPath 是本包的链上路径，必须与 gnomod.toml 的 module 一致。
//
// 用它派生 realm 地址，而不是读 cur.Address()：SetRealm 会把**当前帧**的
// cur 改写成被切换的身份，此后 cur.Address() 拿到的是那个 EOA，不是 realm。
// 实测后果很具体：IssueCoins 会把这笔押金发给测试身份而非金库，
// 等到 Withdraw 真要转账时才报 "source address … has ; cannot send"。
const realmPath = "gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault"

// 身份切换必须内联写 testing.SetRealm(...)，不能包成 helper。
//
// 这一点踩过一次，原因是 SetRealm 的作用域不是上下文、而是**帧**：
// tests/stdlibs/testing/context_testing.go 里它按 m.NumFrames()-4 定位
// 「调用 SetRealm 的那一帧」，把 override 记在 ctx.RealmFrames[frameIdx]。
// 因此 helper 里的 SetRealm 只作用于 helper 自己那一帧，helper 一返回，
// 调用方帧仍然没有 override —— cur.Previous() 会退回成包自身 realm
// （pkgPath 非空），Deposit 立刻报 "payment must come from a direct EOA call"。
//
// 同理要注意两个 Context 陷阱（也都实测踩到）：
//
//  1. testing.GetContext() 不返回 CurrentRealm —— 字段存在但从不填充。
//     于是 SetOriginSend / SetHeight / SetContext 这类「读-改-写」的辅助
//     函数会把 CurrentRealm 写成零值。凡是调用过它们，都必须重新
//     SetRealm 一次（且同样要内联在当帧）。
//
//  2. SetOriginSend 设置的是粘滞信封，会影响后续所有 Deposit。
//
// makeVault / fund 内部可以自己 SetRealm，因为它们的业务调用就在自己帧内。

// fresh 清空全局状态，让每条测试从同一基线开始。
// vaults 是同包变量，测试可直接重置；生产路径没有这个入口。
func fresh() {
	vaults = nil
}

// makeVault 以 alice 身份建一个 2-of-2（bob、carol）金库，窗口 72 小时，
// 备用地址为 backup，返回其 id。
func makeVault(cur realm) int {
	fresh()
	testing.SetRealm(testing.NewUserRealm(alice))
	return CreateVault(cross(cur), 2, backup, 72*3600, bob, carol)
}

// fund 以「alice 直接 EOA 调用」的形式给金库存入 amt ugnot。
//
// 两步必须同时设置，缺一不可：
//
//	testing.IssueCoins     —— 让 realm 地址上真的有这笔钱。Withdraw / Execute
//	                          真要转出去时 banker 会检查真实余额，只记账不发币
//	                          会在转账那一步失败。
//	testing.SetOriginSend  —— 让信封金额与之一致。receivedUgnot 读的是信封
//	                          （unsafe.OriginSend），不是余额。
//
// 只设信封，测试会「报出」一笔从未到账的钱；只设余额，Deposit 会因信封为
// 空而 panic。F17 记录了这条结论。
//
// 注意两个 Context 陷阱（实测踩到，都属于「看着无害」的类型）：
//
//  1. testing.GetContext() 不返回 CurrentRealm —— Context 结构体里有这个字段，
//     但 GetContext 从不填充它。于是 SetOriginSend / SetHeight / SetContext
//     这些「读-改-写」的辅助函数会把 CurrentRealm 写成零值 realm，
//     此后 cur.Previous() 就不再是 alice，Deposit 会报
//     "payment must come from a direct EOA call"。
//     所以凡是调用过它们，都必须重新 SetRealm 一次（且要内联在当帧）。
//
//  2. SetOriginSend 设置的是粘滞信封，会影响后续所有 Deposit。
func fund(cur realm, id int, amt int64) {
	coins := chain.NewCoins(chain.NewCoin("ugnot", amt))
	testing.IssueCoins(chain.PackageAddress(realmPath), coins)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(alice)) // 必须排在 SetOriginSend 之后：它会清掉 CurrentRealm
	Deposit(cross(cur), id)
}

// advance 把区块时间向前推 secs 秒。
//
// 用 GetContext / SetContext 而不是 SkipHeights：后者会重建 Context 并清空
// OriginCaller / CurrentRealm / ChainID（F1 记录的陷阱）。这里只改 Time，
// 其余字段原样带回。
//
// 但它也受上面第 1 条陷阱影响 —— SetContext 会把 CurrentRealm 写成零值，
// **所以 advance 之后必须重新 SetRealm**。各测试里这一点是显式写出来的，
// 不靠 advance 自己恢复身份（它拿不到调用方帧，做不到）。
func advance(secs int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(secs) * time.Second)
	testing.SetContext(ctx)
}

// expectPanic 断言 revive 捕获到了 panic，且文案正是 want。
//
// 为什么必须用 revive 而不是 recover：业务函数是 crossing 调用，panic 跨了
// realm 边界，普通 recover 在隔离的 realm 帧里捞不到（isRealmBoundary）。
// revive 是测试模式专用的跨 realm 捕获入口，官方示例见
// examples/gno.land/r/tests/vm/tests_test.gno。
//
// 文案做精确比较是刻意的：这些字符串就是 README §7 承诺的「信息清晰」，
// 措辞变了应该让测试失败，而不是被 Contains 模糊放过。
func expectPanic(t *testing.T, r interface{}, want string) {
	if r == nil {
		t.Fatalf("expected panic %q, got none", want)
	}
	if got := fmt.Sprintf("%v", r); got != want {
		t.Fatalf("panic = %q, want %q", got, want)
	}
}

// ---- 0. 冒烟：建库 + 存款 ----

// TestCreateAndDeposit 是 W1 的冒烟测试：建库 → 存钱 → 断言余额与归属。
//
// 调用形式是测试正确性的关键，两步都不能省：
//
//	testing.SetRealm(testing.NewUserRealm(alice))
//	—— 把当前执行上下文切成 alice 这个 EOA。不设置的话，
//	   cur.Previous() 拿到的是空地址，owner 会是零地址。
//
//	CreateVault(cross(cur), ...)
//	—— 必须 cross。非 cross 调用下 cur 的 prev 是 truly-nil，
//	   业务函数里 cur.Previous() 会直接 panic（F16）。
//
// 守护人用变参传入，与真实 CLI 的 `-args 2 -args <backup> -args <window> -args <g1> -args <g2>`
// 一一对应，测试路径与生产路径同形（F13）。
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

// TestThresholdNotReached：M=2、只有 1 票时，即使窗口早已过去也不能执行。
// 挡住的是「单个守护人独自把金库搬走」—— 这是社交恢复最直接的滥用方式。
func TestThresholdNotReached(cur realm, t *testing.T) {
	id := makeVault(cur)
	fund(cur, id, 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	RequestRecovery(cross(cur), id)
	Vote(cross(cur), id)

	advance(72*3600 + 1) // 窗口已过，唯一欠缺的就是票数

	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, revive(func() { Execute(cross(cur), id) }), "threshold not reached")

	v := mustGet(id)
	if v.Owner != alice || v.Balance != 100 || v.State != RECOVERING {
		t.Fatalf("failed Execute mutated state: owner=%s balance=%d state=%v", v.Owner, v.Balance, v.State)
	}
}

// ---- 2. 时间锁：窗口未满不能执行 ----

// TestWindowNotElapsed：满票也不能抢跑，且边界精确到 1 秒。
//
// 边界断言是这条测试的重点。若写成「推进 72 小时后再等一会儿」，窗口
// 无论被实现成 >= 还是 >，测试都会通过；这里刻意在到期前 1 秒再试一次，
// 把「差不多到了」排除掉。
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
	testing.SetRealm(testing.NewUserRealm(stranger)) // advance 清掉了 CurrentRealm，必须重设身份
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

// TestOwnerCancel：票满 M 之后 owner 仍能否决，且否决后执行不了。
// 这是「私钥还在手上」这一侧唯一的自保手段，也是本协议
// 允许任何人发起恢复的正当性来源 —— 发起不产生权限增量。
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

// TestNonGuardianVote：灌票的第一道闸。owner 自己也不在名单里，
// 所以 owner 同样投不了 —— 身份判定只看名单，不看出身。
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

// TestDuplicateVote：投票按地址去重（hasVoted）。允许重复投票等于让一个
// 守护人自己凑满阈值，社交恢复就退化成了单签。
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

// TestMutateWhileRecovering：RECOVERING 期间冻结一切配置与资金出口。
//
// 最关键的是 SetBackup：若允许在投票中途改目的地，守护人只要在票满之后
// 把 backup 改成自己，整个「目的地注册时锁定」的设计就失效了 —— 那是本项目
// 的第一层防御。Withdraw 一并冻结，否则 owner 可以把余额转空，
// 让一次严格执行的投票变成空转。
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

// TestSpoofedCaller：不存在任何接受「调用者地址」的入口，身份只来自
// cur.Previous()。这条测试同时证明三件事：
//
//	① 签名里出现 address 参数，也不影响鉴权（那是收款人 / 守护人）；
//	② 发起者由调用者决定，不由参数决定；
//	③ 自称是某个守护人没有用，判定只看名单。
//
// 若要新增一个函数，这条测试是提醒：不要引入 caller address 参数。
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

// TestFailedExecuteRollsBack：Execute 被拒时，状态必须原样。
//
// 界限要说清楚：真正的「回滚」是链上交易层保证的 —— 一笔交易里任何 panic
// 都会撤销该交易的全部写入。单元测试没有交易层，revive 只捕获 panic，
// 已写入的状态会留下。所以这条测试验证的不是回滚机制，而是**更前面的
// 保证**：Execute 的所有检查都排在第一次写状态之前，因此被拒时根本
// 没有东西需要回滚。这比依赖回滚更可靠。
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

// TestInvalidParams：README §3 接口表里每一条约束都要有对应断言。
//
// 第 9 条在原清单里的特殊之处是它对应两个真实缺陷：未校验的 windowSecs
// 会让时间锁整层失效（0 秒窗口 = 没有否决期），重复的守护人地址会让阈值
// 在数学上永远不可达（一次永久且无声的死锁）。所以这里不只断言「panic 了」，
// 还断言失败后没有留下半成品状态。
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

// TestWithdrawOwnerOnly：Withdraw 是 D1 补上的出口，也是唯一能让资金
// 不经恢复流程流出的路径，所以它的每一条前置都必须有断言。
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

// TestExecuteHandsOverOwnership：这是整套测试里唯一证明「恢复真的能成」的
// 一条。其余各条证明的是「不该成的成不了」—— 只有那类断言的话，一个
// 永远拒绝执行的实现也能全部通过。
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

// TestAddGuardianOwnerOnly：AddGuardian 是 D9 的非对称设计 —— 增只让 N 变大，
// 因此不必与阈值共同提交；删会让 N 变小，只能走 SetGuardians。
// 这条测试同时钉住「阈值不变」这个关键语义。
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
