# 待确认问题清单（OPEN-QUESTIONS）

两份清单。**A 区**在写代码之前必须有答案。**B 区**在对应阶段之前解决即可，不阻塞骨架。

> **2026-11-27 更新：A 区已全部解决（F1–F19，均附源码原文或实测记录）。** 其中 F18 为 onyx 部署链路，F19 为 private 包的重部署语义 —— 两条都是实际跑链得出的，不是读文档。
> 技术设计草案见 `DESIGN.md`。

---

## 已核实事实（2026-11-27，源码级，可直接引用）

查证来源：`docs.gno.land` 当前文档 + `github.com/gnolang/gno` master 源码。
每条都附了原文，后续改动若与此冲突，以重新查证为准。

### F1 · 测试环境能精确控制时间，`windowSecs` 方案成立 ✅

`gnovm/tests/stdlibs/testing/context_testing.gno` 原文：

```gno
func SkipHeights(count int64) {
	ctx := GetContext()
	toHeight := ctx.Height + count
	toTime := ctx.Time.Add(time.Duration(count*5) * time.Second)
	SetContext(Context{Height: toHeight, Time: toTime})
}
```

结论：`testing.SkipHeights(n)` 同时推进高度 n 与时间 5n 秒。**原先担心的「窗口期不可测」不成立。**

### F2 · 更关键：可以不经 SkipHeights，直接改写上下文时间

`testing` 包公开了 `Context` 结构体与读写函数（同文件）：

```gno
type Context struct {
	CurrentRealm runtime.Realm
	OriginCaller address
	OriginSend   chain.Coins
	OriginSpend  chain.Coins
	ChainID      string
	Height       int64
	Time         time.Time
}

func GetContext() Context
func SetContext(ctx Context)
func SetHeight(height int64)
```

因此测试里可以直接：

```gno
ctx := testing.GetContext()
ctx.Time = ctx.Time.Add(72 * time.Hour)   // 精确跳到窗口期满
ctx.Height += 51840
testing.SetContext(ctx)
```

**⚠ 陷阱（务必记住）：`SkipHeights` 内部是 `SetContext(Context{Height:…, Time:…})`，重新构造一个 Context，其余字段全为零值。调用它会把 `OriginCaller`、`CurrentRealm`、`ChainID` 一并清空。** 所以要么「先 SkipHeights，再设调用者」，要么直接用 F2 的 GetContext/SetContext 改字段。选后者，因为不破坏上下文。

### F3 · 时间源确认是区块时间，不是墙上时钟

`gnovm/stdlibs/time/time.go` 原文：

```go
func X_now(m *gno.Machine) (sec int64, nsec int32, mono int64) {
	if m == nil || m.Context == nil { return 0, 0, 0 }
	ctx := execctx.GetContext(m)
	return ctx.Timestamp, int32(ctx.TimestampNano), ctx.Timestamp*int64(time.Second) + ctx.TimestampNano
}
```

结论：`time.Now()` 读的是执行上下文里的区块时间戳。测试里 `ctx.Time` 改了什么，`time.Now()` 就看到什么。A5 同时解决。

### F4 · 测试侧的调用者/身份构造 API（解决 A3、A4）

`testing` 包公开：`SetOriginCaller`、`SetOriginSend`、`SetOriginSpend`、`SetRealm`、`NewUserRealm(addr)`、`NewCodeRealm(pkgPath)`、`IssueCoins(addr, coins)`、`MakeRealm(addr, pkgPath, prev)`、`OriginRealm()`。

`MakeRealm` / `OriginRealm` 的源码注释明确写了它们的用途——**专门为断言 `Previous()` 构造 cur 链**：

```
// aliceRealm := testing.MakeRealm(alice, "", testing.OriginRealm())
// crossed := testing.MakeRealm(crypto.AddressFromPkgPath(p), p, aliceRealm)
// o.OwnedByPrevious(0, crossed)   // observes Previous() == aliceRealm
```

这同时反证了 `realm.Previous()` 在当前版本仍存在，是本项目身份派生模型的可用基础。

### F5 · 测试函数签名确认，且子测试支持 crossing 形式

`counter_test.gno` 实测通过的形式：`func TestIncrement(cur realm, t *testing.T)`。
`testing.T.Run` 的签名分派支持 `func(*T)` 与 `func(realm, *T)` 两种，后者继承父测试的 `cur`。

### F8 · 收款只能「推」，不能「拉」（解决 A2 的一半）

`chain/banker/banker.gno` 源码：`SendCoins(from, to, amt)` 内有 `if b.pkgAddr != from { panic(...) }`。
Effective Gno 原文更直接：

> **Pulling coins from the caller** — **not possible** in current gno. Every `banker.SendCoins(from, to, amt)` requires `from == pkgAddr` (your own realm's address); there is no ERC-20-style `transferFrom`. Payment flow is push-only via `-send`.

结论：用户存款只能靠交易附带 `-send`，钱落到 realm 地址。没有任何「从调用者账户划扣」的能力。

### F9 · 读「本次到账金额」的正确写法（解决 A2 的另一半）

Effective Gno 与安全指南 §5.5 给出成对模式，且**明确指出只用 `IsUser()` 是错的**：

```gno
func BuyThing(cur realm, ...) {
    if !cur.Previous().IsUserCall() {  // GOOD；IsUser() 是 BAD
        panic("must be called directly by an EOA")
    }
    if unsafe.OriginSend().AmountOf("ugnot") != price {
        panic("wrong payment amount")
    }
}
```

原因（原文要点）：`unsafe.OriginSend()` 返回**原始交易信封**，不是本 realm 实收。中间若隔了包装 realm 或 `maketx run` 的临时 realm，信封金额可能已被中间人吃掉；而 `IsUser()` 同时接受 `IsUserCall()`（纯 EOA）与 `IsUserRun()`（临时 realm），所以守卫失效。`IsUserCall()` 只在 `cur.Previous().PkgPath() == ""` 时为真，此时金币**保证**已落到本 realm 地址。

**与 §5.8 的表面冲突及裁定**：§5.8 说「声明了 crossing 函数又 import `chain/runtime/unsafe` 即红旗」，但 §5.5 要求用 `unsafe.OriginSend()`。裁定：`unsafe` 仅用于读信封金额，绝不用于取身份；import 集中到单独文件 `payment.gno` 并注释。

### F10 · `RealmSend` banker 是永久授权 —— 实现红线

`banker.gno` 源码注释原文：

> minting a banker is an IRREVOCABLE grant of spending authority over that address. Passing a realm value to code you do not fully trust is therefore equivalent to handing over that authority permanently.

`BankerTypeRealmSend` 可持久化、可跨交易、无过期无撤销。**谁持有它，谁就能花掉 realm 地址上全部金库的钱。**
例外：`BankerTypeOriginSend` 因构造时携带 `rlm`（realm 值）而**不可持久化**，是安全的。
另：`NewBanker` 内部要求 `rlm.IsCurrent()`，所以必须传 `cur`，不能传 `cur.Previous()`。

### F11 · `OnSend`/授权类细节：`NewReadonlyBanker()` 无需 realm 权能

`BankerTypeReadonly` 不能通过 `NewBanker` 构造（会 panic），必须用 `banker.NewReadonlyBanker()`。
只读路径（`Render`）应使用它，避免在非 crossing 函数里需要 realm 句柄。

### F6 · `std` 包在当前 master 已不在 stdlibs 中，相关能力拆到 `chain/*`

交接文档 §5.5 的示例用 `cur.Previous().Address()`（语言层，仍有效）；但**测试辅助函数不再挂在 `std` 下**。
当前 `chain` 系包：`chain`（Emit、Coin/Coins、CoinDenom）、`chain/runtime`（AssertOriginCall、ChainID、ChainHeight）、`chain/banker`（四种 BankerType、GetCoins/GetCoin/SendCoins/IssueCoin/RemoveCoin）、`chain/markdown`。
旧的 `std.TestSetOrigCaller` 一类别名已改为 `testing.SetOriginCaller` 等。**凡是引用 `std.*` 的旧代码与旧文档，一律按此换算。**

### F7 · 网络事实确认（交接文档正确）

测试网 `onyx-1` 为当前网（2026-09-28 上线，跑主网代码），RPC `https://rpc.onyx.testnets.gno.land:443`。
主网 `gnoland-1` 已于 2026-09-12 上线，RPC `https://rpc.gno.land:443`，**无水龙头**。故只能用测试网。

### F12 · `MsgCall` **无法**传递 `[]address` 参数（实测，W1 拦下来的设计缺陷）

**结论**：用 `gnokey maketx call`（以及同样走 `MsgCall` 的 gnoweb Run 页面）**不可能**给 `[]address` 形式
的参数传值。三种写法全部失败，已逐一实测：

| 尝试 | 结果 |
|---|---|
| 重复 `-args`（每个地址一个） | `wrong number of arguments in call to CreateVault: want 5 got 6` —— CLI 不会把重复 `-args` 合并成切片，每个 `-args` 就是一个独立参数 |
| 单个 `-args` 传逗号串 | `unexpected slice type in contract arg` |
| 单个 `-args` 传 `[]address{...}` 字面量 | 同上，参数解析器只认原生类型、`[N]byte` 与 `[]byte` |

**根因**（源码）：`gno.land/pkg/sdk/vm/keeper.go` 的 `VMKeeper.Call` 对每个 `msg.Args` 调用
`convertArgToGno(arg, argType)`；而 `convert.go` 的 `case *gno.SliceType` 只接受
`Elt == gno.Uint8Type`，其余一律 `panic("unexpected slice type in contract arg")`。

**影响**：冻结接口里的 `CreateVault(cur, guardians []address, …)` 与
`SetGuardians(cur, id, guardians []address, threshold)` **用户根本调不动** ——
这是"链上正确、但没人能调用"的缺陷，属于资格死线级别的问题（评委打开 gnoweb 点不动）。

**→ 已处置（2026-11-27，用户拍板方案 A）**：改为变参并把守护人列表挪到签名末尾。
新签名为 `CreateVault(cur, threshold int, backup address, windowSecs int64, guardians ...address) int`
与 `SetGuardians(cur, id int, threshold int, guardians ...address)`。
行为不变，仅参数顺序与形态改变；README 中英接口表已同步。变参可行性见 F13。

**官方怎么处理**：`examples/gno.land/r/demo/disperse` 同时提供 `DisperseUgnot(cur, addresses []address, …)`
与 `DisperseUgnotString(cur, addresses string, amounts string)`，后者按逗号切分再转调前者。
即：`[]address` 版本只给链上 realm 之间组合调用，人类可调的是字符串版本。

### F13 · 变参 `...address` 可以被 `MsgCall` 传入（实测通过，是 F12 的正解）

同一份 `keeper.go` 里有 `hasVarg` 分支：若是变参函数，则从**最后一个参数的切片元素类型**逐个转换
`msg.Args`，因此重复 `-args` 正好对应变参列表。

实测：`func ProbeVariadic(cur realm, threshold int, guardians ...address) int`，
命令 `… -func ProbeVariadic -args 1 -args <g1> -args <g1> -args <g1>` → `OK!`，
`vm/qeval` 返回 `(301 int)`，即 `len(guardians)=3`、`threshold=1` 均正确。

官方先例：`examples/gno.land/r/sys/params/unlock.gno` 的
`ProposeAddUnrestrictedAcctsRequest(cur realm, addrs ...address)`。

**代价**：变参必须是最后一个参数，所以守护人列表必须挪到签名末尾。

---

### F17 · `testing.IssueCoins` + `SetOriginSend` 可以让「链上余额」与「信封」一致（实测通过，关闭 A6）

源码签名（`gnovm/tests/stdlibs/testing/context_testing.gno:112`）：

```gno
func IssueCoins(addr address, coins chain.Coins)
```

实测（W2 临时验收测试，跑完即删，正式套件在 W4）：

```gno
testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000)))
testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
Deposit(cross(cur), id)     // 记账 1000，realm 也真有 1000
```

结论：**A6 判据成立**——两条同时设之后，存 1000 → `Withdraw` 400 → `Execute` 付 600 全程无 panic（`payUgnot` 真的能从 realm 地址付款）。若只设信封不设余额，`Execute` 会在 `SendCoins` 处失败，可据此区分。

同时验证了两件事：

1. **时间推进**：`ctx := testing.GetContext(); ctx.Time = ctx.Time.Add(...); testing.SetContext(ctx)` 之后，`Execute` 的窗口判断按推进后的时间走（`MinWindowSecs+1` 秒即通过）。未推进时 panic `recovery window has not elapsed`。
2. **`Execute` 终态**：`Owner == BackupAddr`、`Balance == 0`、`Guardians == nil`、`Threshold == 0`、`RecoveryCount == 1`、`State == ACTIVE`。

---

### F18 · onyx 部署链路（命名空间 / gpao / 打包 / faucet）

**网络**：chain-id `onyx-1`，RPC `https://rpc.onyx.testnets.gno.land:443`（`/status` 实测可达，height 已过 145 万）。

**命名空间是从创世启用的，路径必须带自己的地址。** 链上 `gno.land/r/sys/names/verifier.gno` 包注释原文：

> Two namespace shapes grant deploy authority when enforcement is enabled:
> 1. PA (personal-address) namespaces — `gno.land/{r,p}/<addr>/*` — the deployer's address string equals the namespace literal. Anyone can deploy under their own address.
> 2. Registered-name namespaces — `gno.land/{r,p}/<name>/*` — r/sys/users has a (name → addr) mapping …

onyx 在创世时用 `names.Enable` 打开了校验（`misc/deployments/onyx.gno.land/README.md`：`Namespace enforcement: r/sys/names.Enable runs as a genesis MsgCall`）。所以 `gno.land/r/dev/guardianvault` 会被拒，包路径已改为 `gno.land/r/g1rq2w5m…/vault`。

**gpao 不是可选环节。** `contribs/gpao/README.md`：inert 策略下「anyone may submit a package with MsgAddPackage, but it is stored **inert** — not typechecked, not executed, not importable. A package only becomes active once an address in the chain's PkgApprovers param sends MsgEnablePackage」；onyx 的 `pkg_approvers` 只有 gpao 一个地址（`g1yaee4f…`）。所以流程是：提交 → 等 gpao 验证并广播激活 → 再用 `vm/qpkg_json` 确认。

**`addpkg` 的 `-pkgdir` 会带上测试文件。** `gno.land/pkg/keyscli/addpkg.go` 用 `gno.MustReadMemPackage(cfg.PkgDir, cfg.PkgPath, gno.MPUserAll)`，而 `MemPackageType.ExcludeGno` 里 `MPUserAll` 的注释就是 `// include all files.`（`gnovm/pkg/gnolang/mempackage.go:744`）。直接 `-pkgdir .` 会把 `_test.gno` 一起上链：多付押金，且让 gpao 的 typecheck 带上 `testing` 依赖。**必须用只含生产文件的暂存目录**，见 `scripts/deploy.sh`。

**faucet 需要人机验证。** 页面 `https://faucet.gno.land` 是 Faucet Hub（带 reCAPTCHA）；其 onyx 后端 `https://faucet.onyx.testnets.gno.land` 是 JSON-RPC，方法 `drip`，参数 `["<addr>", "<amount>"]`，但裸调返回 `401 unable to verify IP request, invalid number of requests`。**首次领币必须由人在浏览器完成，脚本无法代劳。**

**空账户下的模拟结果**（`scripts/deploy.sh --dry-run`）：交易组装、签名、RPC 全部通过，最后停在 `std.UnknownAddressError: account g1rq2w5m… does not exist`。这说明除余额外链路无误，领到币即可直接提交。

**部署结果（2026-11-27 实测）**：领到 300 GNOT 后一次成功。

| 项 | 值 |
|---|---|
| 首次部署 | 高度 1451853，tx `JwBCOWaI0k1lo+5or+rs+HY1Yps788R3XOLabsH2Hg0=`，gas used 29,099,186 |
| gpao 激活耗时 | **25–60 秒**（首次约 27 秒；另一次更新因验证耗时排队约 60 秒） |
| 激活判定 | `vm/qinertpaths` 里不再出现该路径；`vm/qrender` 能返回页面 |
| 公开访问 | `https://onyx.testnets.gno.land/r/g1rq2w5m…/vault` HTTP 200（索引页与详情页均 200） |
| 手续费 | addpkg 约 30,555 ugnot，建库约 2,481,101 gas，存款约 3,410,599 gas。300 GNOT 足够整轮开发 |

**查询包状态要用 `vm/qinertpaths`，不是 `vm/qpkg_json`。** 后者对 inert 包直接报 `package not found`，无法区分「没上链」与「在等审批」；`qinertpaths` 是唯一能分辨这两者的只读入口（`handler.go:115`）。另注意 `vm/qpackage` 这个端点**不存在**（实测 `unknown vm query endpoint`）。

---

### F19 · 公开包上链即永久冻结，只有 `private = true` 的包能原地更新（实测）

**链上没有 `updatepkg` / `deletepkg`。** `gnokey maketx --help` 的子命令只有 `send / session / addpkg / enablepkg / rejectpkg / call / run`，其中 `rejectpkg` 只对 inert 包有效。

重部署的判定在 `gno.land/pkg/sdk/vm/keeper.go:894`：

```go
if !pv.Private {
    return ErrPkgAlreadyExists("package already exists: " + pkgPath)
}
```

`keeper_inert.go:196` 是同一规则的 inert 分支（`if perr != nil || !liveGm.Private`）。所以：

- **公开包一旦激活就不可覆盖**，连内容完全相同的重提交也会被拒。
- `private = true` 的包允许被**它的 creator 地址**覆盖（`keeper_private_redeploy_test.go` 的标题即 `PrivateRedeployIsCreatorBound`）。
- 这是**单向门**：`keeper.go:753` 的 `if priorPrivate && !gm.Private` 禁止 private 包再被公开包替换。
- `private` 必须是 realm 路径（`keeper.go:756`），`r/` 符合。
- **`private` 不限制调用，也不限制源码读取。** gnoweb 里 `Private` 只用于显示一枚标记（`components/overview_build.go:271`），没有任何读取控制。审批流程与其他包完全相同，同样走 inert + gpao。

**实测结论**（本机，onyx-1）：

1. 先部署了公开的 `…/guardianvault`，随后确认它无法被覆盖 —— 只能换路径。
2. 把 `gnomod.toml` 改成 `private = true` 并部署到 `…/vault`，一次通过。
3. 原样重部署同一个 private 包：**成功**（高度 1451880），说明内容未变也不会撞 cache 拒绝。
4. 改 `render.gno` 加一行版本标记后重部署（高度 1451905），在审批等待期间渲染出的**仍是旧版**；约 60 秒后 `_Live code: 0.1.0_` 出现 —— 覆盖确认生效，且更新期间旧版本持续对外服务，不造成停机。

因此本项目选择 `private = true` + 短路径 `vault`：W4 修 bug、W5 改界面都能覆盖同一地址，链接永久不变。代价是 gnoweb 上会显示 private 标记，这一点在 README §10 里已如实说明。

**顺带一条硬约束：包名必须等于路径最后一段。** `gno lint` 会直接拦下 `package name "guardianvault" does not match path element "vault"`（`code=gnoPackageNameMismatchError`）。所以改用 `/vault` 时，五个 `.gno` 文件的 `package` 声明一并改为 `vault`；文件名保持不变（Gno 不要求文件名匹配包名）。

---

### F20 · 测试里 `SetRealm` 的作用域是「帧」而不是「上下文」，三个连带陷阱（实测）

写 W4 测试时连续踩了三个坑，症状都不指向根因，记下来免得重犯。

**① `SetRealm` 绑定到调用它的那一帧，所以不能封装成 helper。**

`gnovm/tests/stdlibs/testing/context_testing.go` 里的定位逻辑：

```go
// We want to set the Realm of the frame where testing.SetRealm is being called, hence -3-1.
for i := m.NumFrames() - 4; i >= 0; i-- {
    if fr := m.Frames[i]; fr.Func != nil && fr.Func.PkgPath != "testing" {
        frameIdx = i
        break
    }
}
```

它从 `NumFrames()-4` 开始**向更早的帧**找第一个不属于 `testing` 包的帧，把 `ctx.RealmFrames[frameIdx]` 设成 override。

后果：在 `func asUser(a address) { testing.SetRealm(...) }` 里调用时，往上找会跳过 helper 自己、落到**调用 helper 的那个帧**。实测把 `cur` 改写到了测试函数帧上 —— 看着「生效了」，但 helper 内部的业务调用与调用方的语义并不相同。结论：**身份切换一律内联**；`makeVault` / `fund` 这类 helper 可以自己 `SetRealm`，但那只在它们的业务调用同帧时成立。

**② `SetRealm` 会把当前帧的 `cur` 变量一并改写成被切换的身份。**

同一个函数里：

```go
sv.Fields[0].V = gno.StringValue(currRealmAddr)   // cur.addr
sv.Fields[1].V = gno.StringValue(currRealmPkgPath) // cur.pkgPath
```

实测：`testing.SetRealm(NewUserRealm(alice))` 之后，同一帧里 `cur.Address()` 从 realm 地址变成了 `alice`。

于是 `testing.IssueCoins(cur.Address(), …)` 会把押金发给测试身份而不是金库，而 `Deposit` 只记账不转账，**当场看不出问题**；直到 `Withdraw` 真要转账，才报

```
panic: source address g1rhgm6z… has ; cannot send 100ugnot
```

正确写法是从包路径派生：`testing.IssueCoins(chain.PackageAddress(realmPath), …)`。

**③ `GetContext()` 不返回 `CurrentRealm`。**

```go
func GetContext() Context {
    originCaller, origSend… := getContext()
    return Context{OriginCaller, OriginSend, OriginSpend, ChainID, Height, Time} // 没有 CurrentRealm
}
```

字段在结构体里，但从不填充。所以 `SetOriginSend` / `SetHeight` / `SetContext` 这些「读-改-写」的辅助函数回写时会把这一个字段写成零值。凡是调用过它们，之后都要重新 `SetRealm` 一次。

反过来，`advance`（只改 `Time` 再 `SetContext`）之后 identity override 仍在 `ctx.RealmFrames` 里，不会被清掉 —— 但测试里仍然显式重设，不依赖这个细节。

**④ 一条经验：`revive` 里的跨 realm panic 可以正常捕获**，`fmt.Sprintf("%v", r)` 得到的就是 panic 文案本身（与官方 `examples/gno.land/r/tests/vm/tests_test.gno` 一致），可以精确比较 —— 这对「断言 panic 文案与文档一致」很有用，不必用 Contains 放过措辞变化。

---

### F21 · 覆盖部署会重置 realm 状态，不是热替换（源码 + 实测）

**结论**：对 private 包重复 `addpkg`，代码会被替换，但**该 realm 的全局变量回到零值**，旧对象被孤立。所以「先部署、后造数据」，不能反过来。

**源码依据**（`gno.land/pkg/sdk/vm/keeper_inert.go`，`EnablePackage` 的替换分支注释原文）：

> `runMemPackage` takes its fresh-package branch when `MachineOptions.PkgPath` is empty, so it silently rebuilds the node and package value over B's **and orphans B's realm objects**.

即替换路径重新运行 MemPackage 的 fresh-package 分支，重建包节点与包对象，旧 realm 对象不再被引用。`keeper.go` 里没有任何「保留旧状态」的分支。

**实测**（onyx-1，2026-11-27）：

| 时点 | 操作 | 渲染结果 |
|---|---|---|
| 高度 1451932/1451936 | 建 vault 0 并存入 1000000 ugnot | 索引页显示 1 个金库、余额 1000000 |
| 高度 1453640 | 以 0.2.0 覆盖部署 | 索引页显示 `No vaults yet`，`vaults` 归零 |
| 高度 1453676+ | 重建 vault 0/1 | 恢复正常 |

**运营含义**：

1. 演示数据必须在**最后一次部署之后**创建；
2. 覆盖前存入的 ugnot 仍在 realm 地址上（banker 余额不动），但新代码里没有金库指向它，等于不可取回 —— 这是 private 重部署权的固有代价；
3. 反过来说，部署者也**不能**通过覆盖把别人的钱转走：他能做的是把账本清空（资金被孤立），做不到归自己。两者都要如实写进 README，不能只写「可以原地更新」这一半。

---

### F22 · gnoweb 原样输出 Markdown 链接，相对路径会 404（实测）

**结论**：在 `Render` 里写 `[#0](0)`，gnoweb 输出的 HTML 是 `<a href="0">`，浏览器按当前 URL 解析成 `/r/<addr>/0`，返回 **404**。正确写法是绝对路径 `/r/<addr>/vault:0`（实测 200）。

**实测**：

| 链接目标 | HTTP |
|---|---|
| `/r/g1rq2w5m…/vault:0` | 200 |
| `/r/g1rq2w5m…/vault0` | 404 |

**实现**：`render.gno` 里保留常量 `realmPath`，`indexLink()` 用 `strings.TrimPrefix(realmPath, "gno.land/")` 拼出 `/r/...`，详情链接在其后加 `:<id>`。顺带一个副作用：`realmPath` 从测试文件搬到生产代码后，测试里的 `chain.PackageAddress(realmPath)` 共用同一常量，不会再出现两处路径不一致。

---

## A 区 · 阻塞项

| # | 问题 | 状态 |
|---|---|---|
| A1 | 测试能否推进区块时间 | **已解决**（F1/F2）。可直接精确设定 `ctx.Time`，`windowSecs` 设计无需改动 |
| A2 | realm 如何接收原生 `ugnot`、如何读取本次附带金额 | **已解决**（F8/F9）。推模式收款 + `IsUserCall()` 与 `OriginSend()` 成对；付款用 `RealmSend` banker，`from` 必须为本 realm 地址 |
| A3 | `cur.Previous()` 与 `IsUserCall()` 确切语义 | **已解决**（F4/F9）。`cur.Previous().PkgPath() == ""` 即纯 EOA；跨 realm 调用时 PkgPath 非空。身份永远从 `cur.Previous()` 派生 |
| A4 | 测试里模拟不同调用者 | **已解决**（F4）：`SetOriginCaller` + `SetRealm`，或 `MakeRealm` 显式构造 cur 链 |
| A5 | `RequestedAt` 的时间源 | **已解决**（F3）：`time.Now()` 即区块时间，测试可控 |
| A6 | 单元测试里如何让「链上余额」与「OriginSend 信封」一致 | **已解决**（F17）：`testing.IssueCoins(realmAddr, …)` + `testing.SetOriginSend(…)` 同时设，实测存 1000 → 取 400 → 执行付 600 全程通过 |

> **A2 的额外收获（写代码前必须记住）**：同一 realm 的所有 vault 共用**一个 realm 地址**。因此绝不能靠 `banker.GetCoins(realmAddr)` 区分各 vault 的余额——内部 `Balance int64` 记账不是可选优化，而是唯一正确做法。这反过来验证了 §5 的数据模型。

## B 区 · 非阻塞项 —— 对应阶段前决定

| # | 问题 | 当前立场 |
|---|---|---|
| B1 | 工具链确切版本（`gno version` 输出） | 交接文档同时出现 `0.9` 与 `v1.8.0` 两种说法。装完立刻钉版本，按实际版本调整 `gnomod.toml` |
| B2 | 当前版本部署命令是否仍为 `addpkg` | 暂按交接文档假定。部署时以 `gnokey` 帮助输出为准 |
| B3 | Gno 里零地址的比较写法 | 需要一个确定表达式，不许自己发明 |
| B4 | 存储押金与 realm 体积 | 约 100 ugnot/字节。首次构建后实测；若体积偏大，先精简注释，别等押金变成负担 |
| B5 | `gno mod init` 是否仍是当前建包方式 | 目录里见到 `gnomod.toml` 与 `gnowork.toml` 并存，master 有模块化调整。建包时以 `gno mod --help` 为准 |

---

## 设计决策（已确认）

这些相对原始交接文档改动了接口。

| # | 决策 | 理由 | 状态 |
|---|---|---|---|
| D1 | 新增 `Withdraw(cur, id, to, amount)`，仅 owner、仅 `ACTIVE` | 原接口**除了「假装丢私钥走恢复」之外没有任何取款路径**。只能靠恢复才能取空的金库，不是钱包 | 已确认 |
| D2 | `windowSecs` 下限 1 小时、上限 30 天 | 原接口对 `windowSecs` 不做任何校验。设成 0 会让第③层的时间锁整体失效，把否决权变成与守护人的竞速 | 已确认 |
| D3 | 守护人名单非空、至多 10 个、不得重复 | 名单有重复且 `threshold` 高于**去重后**人数时，恢复在数学上永远不可达——一次永久、无声的死锁 | 已确认 |
| D4 | `Execute` 把所有权移交 `BackupAddr`，清空守护人，记录 `RecoveryCount` | 否则金库最终归一个已知丢失的私钥所有，余额为零，且无法重新登记 | 已确认 |
| D5 | `Render` 分两视图：`""` 为索引，`"<id>"` 为详情 | 原规格只描述了详情视图，没说 `path` 里装什么 | 已确认 |
| D6 | v1 不做 GRC20、不做所有权转移、不做守护人变更延迟 | 控范围。三项都写进 README §3 作为「显式省略」，而不是含糊带过 | 已确认（2026-11-27） |
| D7 | `CreateVault` / `SetGuardians` 的守护人列表改为**变参且置于末尾** | `MsgCall` 传不了 `[]address`（F12），原签名用户与评委都调不动。变参已实测可用（F13）。函数总数后因 D9 增为 10 个 | 已确认（2026-11-27） |
| D8 | 阈值由调用方显式传入，只约束 `1 <= threshold <= len(guardians)`；**不写死常量、不按人数自动推导、也不设强制下界** | 见下方「D8 的取舍」 | 已确认（2026-11-27） |
| D9 | 新增 `AddGuardian(cur, id, guardian)`：仅 owner、仅 `ACTIVE`，只追加、不改阈值；**不提供对称的 `RemoveGuardian`** | 加人是高频操作，而 `SetGuardians` 要求整份名单重抄（抄错一个就是永久性配置错误）；追加只让 N 变大、`threshold <= N` 恒成立，只会让凑票更容易；删除会把 N 减到低于 M，属永久死锁方向，必须与阈值一起提交 | 已确认（2026-11-27） |
| D10 | 链上包路径定为 `gno.land/r/g1rq2w5m…/vault`，且 `gnomod.toml` 带 `private = true` | 公开包上链即永久冻结（F19），而 W4 要修 bug、W5 要改 `render.gno`，必须能覆盖同一地址。`private` 只约束「谁能重部署」，不限制调用与源码读取；代价是 gnoweb 显示一枚 private 标记，已在 README §10 如实写明 | 已确认（2026-11-27） |
| D11 | 界面的四个展示决定：双单位余额、按距离取精度的倒计时、`Active/Recovering/Unprotected` 三态标签、按角色列可执行动作 | 前三条服务于「陌生人 30 秒看懂」：单位换算不必心算、倒计时直接回答「我还有多久能否决」、`Unprotected` 避免把 `threshold 0 of 0` 摊给用户。第四条是限制而非选择 —— `Render` 拿不到调用者身份，个性化不可实现，只能按角色列（DESIGN §6.8）。细节见 README §8 | 已确认（2026-11-27） |
| D12 | 窗口的文档推荐值、示例参数与演示数据由 **72 小时改为 2 小时**；**代码、`MinWindowSecs`/`MaxWindowSecs`、状态机零改动** | 窗口自始是每库参数（`3600..2592000`），代码里不存在 72 小时常量，原文档把它写成「默认值」本身是措辞错误。改取值的原因是测试网不接受伪造时间、`Execute` 必须真等：72 小时使评审与演示视频都看不到移交那一步；2 小时在下限之上留一档余量，避免录像卡在边界。主网仍建议 24–72 小时，不把演示取值带进真实资产。因代码未变，本次**不需要重新部署**（覆盖部署会按 F21 清空金库） | 已确认（2026-11-27，用户提出） |

### D6 的口径（用户原话，作为范围定义，不再讨论）

> 私钥泄露本来这就是最危险的事情，我们项目只负责用户不记得自己的私钥、无法登录对应钱包的情况。

落到文档上：**靶心场景 = 私钥丢失 / 遗忘 / 不可访问，此时没有对手。私钥被盗属于另一个对手模型，明确范围外。**
README 已据此把原「威胁模型」一节改写为 §6「适用边界」，并在 §1 加范围声明。此口径同时是「不做守护人变更延迟生效」的正当理由。

### D8 的取舍（阈值是自由参数，不是公式）

**结论：阈值由 owner 在创建/改名单时自己给，合约只校验区间 `1..len(guardians)`。** 三条候选做法及否掉的理由：

1. **写死常量。** n=1 的配置（守护人 = 一台硬件钱包）会与常量直接冲突；n=5 时固定 2 又太弱。一个常量无法服务 1 到 10 的名单长度。
2. **按人数自动推导。** 常见公式 `floor(n/2)+1`（多数派）、`ceil(2n/3)`、`n-1` 在 n=3 —— 唯一没有争议的标准配置 2-of-3 —— 上结果完全一样，都是 2。也就是说公式在最有用的配置上**不带来任何收益**，差别只出现在边缘：

   | n | 多数派 | 2/3 | n-1 |
   |---|---|---|---|
   | 1 | 1 | 1 | 0（非法） |
   | 2 | **2（要求全票）** | **2（要求全票）** | 1 |
   | 3 | 2 | 2 | 2 |
   | 5 | 3 | **4（过于苛刻）** | 4 |

   n=2 时任一守护人失联即永久死锁 —— 而本项目的靶心场景恰恰包含「守护人自己也把密钥弄丢了」；n=5 时 2/3 = 4，门槛高到形同不可用。单公式无法同时兼顾「抗串通」与「不能卡死」，而这个取舍取决于守护人是谁（家人 / 同事 / 硬件钱包），只有 owner 知道。
3. **自由参数 + 区间校验（采用）。** 把选择权交回 owner，合约只保证「凑得满」。

**结构性理由（比公式之争更重要）：接口里没有 `SetThreshold`。** 阈值只能与名单在同一次调用中共同提交（`CreateVault` / `SetGuardians`），因此不存在「名单改成 5 人、阈值还停在旧值」的失配；又因名单在校验时已去重，`threshold` 上界即去重后人数，「恢复在数学上永远凑不满票」这种永久死锁在结构上不可能发生。

> **唯一例外是 D9 的 `AddGuardian`**：它只追加、不带阈值。这不削弱上面的论证 —— 追加只让 N 变大、M 不动，`threshold <= N` 依然成立，方向是「更容易凑满票」；而会导致死锁的是删除方向，那条路仍然强制走 `SetGuardians` 整体提交。增与减刻意不对称，不是遗漏。

**已知取舍（用户 2026-11-27 明确接受）：`threshold = 1` 且 n > 1 是合法的。** 此时其余守护人是冗余的 —— 单个守护人即可「发起 + 投票」，只有窗口期内的 `CancelRecovery` 能拦。不加强制下界，理由：(a) D6 已把对手模型排除在外，靶心场景无对手，可用性优先于抗串通；(b) `1-of-3` 只为留一条后门本身是合理用法，强制 `threshold >= 2` 会把这种正当配置一并挡掉。**代价如实写进 README §3：`threshold = 1` 等于单点信任。**

