package vault

// VaultState 表示金库状态。
//
//	ACTIVE ──RequestRecovery──▶ RECOVERING ──Execute──▶ ACTIVE
//	   ▲                             │
//	   └──────CancelRecovery─────────┘
type VaultState int

const (
	ACTIVE VaultState = iota
	RECOVERING
)

// 参数边界。
const (
	MinWindowSecs = int64(3600)    // 1 小时
	MaxWindowSecs = int64(2592000) // 30 天
	MaxGuardians  = 10
)

// Vault 是一个金库的全部状态。
//
// Balance 为内部记账：所有金库共用同一个 realm 地址，banker 只能取到合计余额。
type Vault struct {
	ID         int
	Owner      address
	BackupAddr address
	Guardians  []address
	Threshold  int
	WindowSecs int64
	Balance    int64 // ugnot

	State       VaultState
	Requestor   address
	RequestedAt int64 // unix 秒
	Votes       []address

	RecoveryCount   int
	LastRecoveredAt int64
}

// vaults 保存全部金库。ID 等于下标且只增不删，因此 vaults[id] 恒成立。
var vaults []*Vault

// mustGet 返回指定 ID 的金库，越界时 panic。
func mustGet(id int) *Vault {
	if id < 0 || id >= len(vaults) {
		panic("no such vault")
	}
	return vaults[id]
}

// requireOwner 断言调用者为 owner。身份取自 cur.Previous()。
func requireOwner(cur realm, v *Vault) {
	if cur.Previous().Address() != v.Owner {
		panic("caller is not the owner")
	}
}

// isGuardian 报告 addr 是否在守护人名单内。
func (v *Vault) isGuardian(addr address) bool {
	for _, g := range v.Guardians {
		if g == addr {
			return true
		}
	}
	return false
}

// hasVoted 报告 addr 是否已投票。
func (v *Vault) hasVoted(addr address) bool {
	for _, a := range v.Votes {
		if a == addr {
			return true
		}
	}
	return false
}

// validateGuardians 校验守护人名单与阈值。
//
// 要求 1..MaxGuardians 个非零且互不重复的地址，且 1 <= threshold <= 人数。
func validateGuardians(guardians []address, threshold int) {
	n := len(guardians)
	if n < 1 || n > MaxGuardians {
		panic("guardian count must be 1..10")
	}
	if threshold < 1 || threshold > n {
		panic("threshold must be within 1..len(guardians)")
	}
	for i := 0; i < n; i++ {
		if guardians[i] == address("") {
			panic("guardian must not be zero address")
		}
		for j := i + 1; j < n; j++ {
			if guardians[i] == guardians[j] {
				panic("duplicate guardian address")
			}
		}
	}
}

// validateWindow 校验窗口长度，合法范围 [MinWindowSecs, MaxWindowSecs]。
func validateWindow(windowSecs int64) {
	if windowSecs < MinWindowSecs || windowSecs > MaxWindowSecs {
		panic("windowSecs must be within 3600..2592000")
	}
}
