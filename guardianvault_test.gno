package guardianvault

import (
	"chain"
	"testing"
)

// 测试用固定地址。全部取自官方示例，可确定性复现。
const (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
	carol = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
)

// TestCreateAndDeposit 是 W1 的冒烟测试：建库 → 存钱 → 断言余额。
//
// 调用形式是测试正确性的关键，两步都不能省：
//
//	testing.SetRealm(testing.NewUserRealm(alice))
//	—— 把当前执行上下文切成 alice 这个 EOA。不设置的话，
//	   cur.Previous() 拿到的是空地址，owner 会是零地址。
//
//	CreateVault(cross(cur), ...)
//	—— 必须 cross。非 cross 调用下 cur 的 prev 是 truly-nil，
//	   业务函数里 cur.Previous() 会直接 panic（实测结论，见 F16）。
//
// 这两条组合起来，业务函数看到的身份链才与真实 MsgCall 同构：
// 上一跳 = alice 的 user realm（PkgPath == ""）。
//
// 守护人用变参传入，与真实 CLI 的 `-args 2 -args <backup> -args <window> -args <g1> -args <g2>`
// 一一对应，测试路径与生产路径同形（见 F13）。
func TestCreateAndDeposit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))

	id := CreateVault(cross(cur), 2, carol, int64(72*3600), bob, carol)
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
	if len(v.Guardians) != 2 {
		t.Fatalf("guardians = %d, want 2", len(v.Guardians))
	}

	Deposit(cross(cur), id)
	if v.Balance != 100 {
		t.Fatalf("balance = %d, want 100", v.Balance)
	}
}
