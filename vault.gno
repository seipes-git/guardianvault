package guardianvault

// CreateVault 创建一个新金库，调用者成为 owner，返回金库 ID。
//
// 参数校验全部前置：任何一条不满足都不留下半成品状态。
// 校验项与 README §3 的接口表逐条对应，没有「顺手多校验」也没有遗漏。
//
// guardians 是变参且必须放在最后，这不是风格选择，是链上调用机制的硬约束：
// MsgCall 的参数转换只支持原生类型与 []byte，`[]address` 会直接 panic
// （unexpected slice type in contract arg），用户用 gnokey / gnoweb 都调不动。
// 改用变参后，重复传入的 `-args` 正好对应变参列表，实测可用。
// 详见 OPEN-QUESTIONS F12 / F13。
func CreateVault(cur realm, threshold int, backup address, windowSecs int64, guardians ...address) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}

	owner := cur.Previous().Address()
	if owner == address("") {
		panic("owner must not be zero address")
	}
	validateGuardians(guardians, threshold)
	if backup == address("") {
		panic("backup address must not be zero")
	}
	validateWindow(windowSecs)

	// 复制入参 slice。调用方仍持有底层数组，若直接存引用，
	// 它可以在创建后改动名单，绕过「守护人名单变更需走 SetGuardians」。
	g := make([]address, len(guardians))
	copy(g, guardians)

	id := len(vaults)
	vaults = append(vaults, &Vault{
		ID:         id,
		Owner:      owner,
		BackupAddr: backup,
		Guardians:  g,
		Threshold:  threshold,
		WindowSecs: windowSecs,
		State:      ACTIVE,
	})
	return id
}

// Deposit 把本次交易附带的 ugnot 记入金库。
//
// 金额不是参数，只取自交易信封 —— 这样「存多少」由链上实际转账决定，
// 不存在「声称存了 100 实际转了 0」的空间。
func Deposit(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)

	amt := receivedUgnot(cur)
	if amt <= 0 {
		panic("no ugnot sent")
	}
	v.Balance += amt
}
