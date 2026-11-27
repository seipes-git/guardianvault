package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// receivedUgnot 返回本次交易付给本 realm 的 ugnot 数量。
//
// 要求上一跳为 EOA 直接调用，拒绝中间 realm 转发与 MsgRun 临时 realm 的付款。
// 本文件是全项目唯一 import chain/runtime/unsafe 的地方，unsafe 仅用于读取
// 信封金额，不用于派生身份。
func receivedUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payment must come from a direct EOA call")
	}
	return unsafe.OriginSend().AmountOf("ugnot")
}

// payUgnot 从本 realm 地址向 to 转出 amount ugnot。
//
// banker 只在函数内创建并使用，不得存入状态或返回给调用方：
// BankerTypeRealmSend 是对 realm 地址的永久授权，而所有金库共用该地址。
func payUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}
