package vault

import "time"

// 本文件实现全部对外函数，也是唯一的鉴权点。
//
// 约定：每个函数首行校验 cur.IsCurrent()，身份一律取自
// cur.Previous().Address()，所有校验前置到首次写状态之前。

// CreateVault 创建一个金库，调用者成为 owner，返回金库 ID。
//
// guardians 为变参并置于末尾：MsgCall 无法传递 []address，重复的 -args
// 正好对应变参列表。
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

	// 复制入参，避免调用方保留并修改底层数组。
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

// Deposit 把本次交易附带的 ugnot 记入金库 id。金额取自交易信封，不是参数。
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

// Withdraw 由 owner 从金库 id 向 to 转出 amount ugnot。仅 ACTIVE 状态可调用。
func Withdraw(cur realm, id int, to address, amount int64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)
	requireOwner(cur, v)

	if v.State != ACTIVE {
		panic("vault is not active")
	}
	if to == address("") {
		panic("recipient must not be zero address")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > v.Balance {
		panic("insufficient balance")
	}

	// 先记账后转账：payUgnot panic 时整笔交易回滚，不会留下半成品状态。
	v.Balance -= amount
	payUgnot(cur, to, amount)
}

// AddGuardian 由 owner 向名单末尾追加一个守护人，阈值不变。
// 仅 ACTIVE 状态可调用；地址须非零、不重复，人数不超过 MaxGuardians。
func AddGuardian(cur realm, id int, guardian address) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)
	requireOwner(cur, v)

	if v.State != ACTIVE {
		panic("vault is not active")
	}
	if guardian == address("") {
		panic("guardian must not be zero address")
	}
	if v.isGuardian(guardian) {
		panic("already a guardian")
	}
	if len(v.Guardians) >= MaxGuardians {
		panic("guardian count would exceed 10")
	}

	v.Guardians = append(v.Guardians, guardian)
}

// SetGuardians 由 owner 整体替换守护人名单与阈值。仅 ACTIVE 状态可调用。
// 删除守护人只能经此入口，以便与新的阈值共同提交。
func SetGuardians(cur realm, id int, threshold int, guardians ...address) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)
	requireOwner(cur, v)

	if v.State != ACTIVE {
		panic("vault is not active")
	}
	validateGuardians(guardians, threshold)

	g := make([]address, len(guardians))
	copy(g, guardians)
	v.Guardians = g
	v.Threshold = threshold
}

// SetBackup 由 owner 替换备用地址。仅 ACTIVE 状态可调用。
func SetBackup(cur realm, id int, backup address) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)
	requireOwner(cur, v)

	if v.State != ACTIVE {
		panic("vault is not active")
	}
	if backup == address("") {
		panic("backup address must not be zero")
	}
	v.BackupAddr = backup
}

// RequestRecovery 将金库切到 RECOVERING 并记录发起时间。任何人可调用。
// 发起者不自动获得选票。
func RequestRecovery(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)

	if v.State != ACTIVE {
		panic("vault is not active")
	}

	v.State = RECOVERING
	v.Requestor = cur.Previous().Address()
	v.RequestedAt = time.Now().Unix()
	v.Votes = nil
}

// Vote 记录调用者的一票。
// 仅 RECOVERING 状态、仅名单内守护人、每人一次，票数不超过阈值。
func Vote(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)

	if v.State != RECOVERING {
		panic("vault not recovering")
	}

	caller := cur.Previous().Address()
	if !v.isGuardian(caller) {
		panic("not a guardian")
	}
	if v.hasVoted(caller) {
		panic("already voted")
	}
	if len(v.Votes) >= v.Threshold {
		panic("enough votes already")
	}

	v.Votes = append(v.Votes, caller)
}

// CancelRecovery 由 owner 取消进行中的恢复，清空票数并回到 ACTIVE。
func CancelRecovery(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)
	requireOwner(cur, v)

	if v.State != RECOVERING {
		panic("vault not recovering")
	}

	v.State = ACTIVE
	v.Votes = nil
	v.Requestor = address("")
	v.RequestedAt = 0
}

// Execute 将余额付给备用地址并把 owner 移交给它，随后清空守护人与票数。
// 任何人可调用；需票数达到阈值且恢复窗口已过。
func Execute(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustGet(id)

	if v.State != RECOVERING {
		panic("vault not recovering")
	}
	if len(v.Votes) < v.Threshold {
		panic("threshold not reached")
	}

	now := time.Now().Unix()
	if now < v.RequestedAt+v.WindowSecs {
		panic("recovery window has not elapsed")
	}

	amt := v.Balance
	v.Balance = 0
	// 零额转账没有意义，部分实现会直接拒绝，因此余额为零时不调用 banker。
	if amt > 0 {
		payUgnot(cur, v.BackupAddr, amt)
	}

	v.Owner = v.BackupAddr
	v.Guardians = nil
	v.Threshold = 0
	v.Votes = nil
	v.Requestor = address("")
	v.RequestedAt = 0
	v.State = ACTIVE

	v.RecoveryCount++
	v.LastRecoveredAt = now
}
