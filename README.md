# GuardianVault

> **文档状态：中文工作版（开发阶段主文档）。**  
> 投稿前需替换为英文版，中文版归档为 `README.zh-CN.md`。英文底稿见 `README.en.md`，  
> 两份内容需在每次设计变更后同步。

**Gno.land 上的社交恢复保险箱。** 钱包主人提前登记一组「守护人」和一个「备用地址」。  
主人丢失私钥后，守护人可以代他把资产搬出来——但只能搬到那个预先锁定的备用地址，  
只能在一个公开倒计时结束后（本演示取 2 小时，主网建议 24–72 小时，理由见 §3），
而且只要主人还没行使否决权。

---

## 1. 问题

自托管钱包只有一种无法自救的故障：私钥丢了。现有方案各有各的失效方式。

| 方案      | 失效方式                                       |
| ------- | ------------------------------------------ |
| 把助记词抄下来 | 物理失窃、火灾、遗失。而且这是单点，不是冗余                     |
| 交给交易所托管 | 你不再自托管。托管方成了新的单点                           |
| 多签      | 防**盗**，不防**丢**。N 把钥匙里你持有一把，丢了之后剩下的按设计本来就不够 |

多签和社交恢复是同一个问题的两半。多签阻止别人拿走你的钱，社交恢复让你丢掉访问权之后还能把钱拿回来。本项目做后半段。

这个需求在信任关系上是不对称的，而正是这种不对称让它可解：守护人必须能够**帮你**，同时在结构上无法**抢你**。

**范围声明：本协议解决「进不去」，不解决「被偷」。** 靶心场景是主人丢失或无法访问私钥，此时没有人持有着他的钥匙。私钥被盗属于另一个对手模型，明确排除在范围之外——理由与后果见 §6.1。把这两件事分开，是这套设计能保持单线状态机的前提。

---

## 2. 信任模型

三个角色，三种不同的权力。

| 角色      | 能做               | 不能做                |
| ------- | ---------------- | ------------------ |
| **陌生人** | 发起恢复请求，开启一个公开倒计时 | 动一分钱               |
| **守护人** | 在主人失联时投票，把钱搬出来   | 指定目的地；搬到别处；推翻主人的否决 |
| **主人**  | 用一笔交易否决任何恢复      | ——（主人是最高权限）        |

四层防护，各自挡住不同的攻击：

| 层级             | 机制                                 | 挡住什么         |
| -------------- | ---------------------------------- | ------------ |
| ① 目的地封闭        | 恢复只能付给注册时锁定的 `BackupAddr`，恢复过程中不可改 | 守护人串通把钱转给自己  |
| ② 主人否决权        | 窗口期内 `CancelRecovery` 任何时刻可用       | 私钥还在手上时的恶意恢复 |
| ③ 阈值 **且** 时间锁 | 需要 M 票 **并且** 窗口期满                 | 单个守护人作恶；抢跑执行 |
| ④ 全程公开         | 请求、投票、否决全是链上状态                     | 事后无法追责       |

**承重的是第①层。** 如果目的地可以等到恢复时再指定，N 个守护人串通就能一笔交易清空金库。把目的地锁死在注册时刻，最坏情况就收敛为：*钱被转到了主人在事先选定、且任何人都能查验的地址*。这是一个有边界的、可审计的结果，而不是一个开放的洞。

---

## 3. 对外接口

所有写操作都是 crossing 函数（`cur realm`）。**调用者身份一律从 `cur.Previous().Address()` 派生**，  
**没有任何函数接受地址参数来识别调用者**——地址只作为数据出现。

| 函数                                                                                           | 谁能调     | 作用                                             | 约束                                                                                               |
| -------------------------------------------------------------------------------------------- | ------- | ---------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| `CreateVault(cur, threshold int, backup address, windowSecs int64, guardians ...address) int` | 任何人     | 创建金库，调用者成为 owner                               | `1 <= threshold <= len(guardians)`（`threshold = 1` 即单点信任，合约不拦）；守护人 1–10 个；地址不得重复；`backup` 非零；`3600 <= windowSecs <= 2592000` |
| `Deposit(cur, id int)`                                                                       | 任何人     | 往金库存入 `ugnot`                                  | 只记入本次调用实际附带的金额                                                                                   |
| `Withdraw(cur, id int, to address, amount int64)`                                            | 仅 owner | 从金库转出 `ugnot`                                  | 仅 `ACTIVE`；`amount > 0`；`amount <= Balance`                                                      |
| `AddGuardian(cur, id int, guardian address)`                                                 | 仅 owner | 往名单末尾追加一个守护人，阈值不变                              | 仅 `ACTIVE`；地址非零且不在名单内；追加后人数 ≤ 10                                                                  |
| `SetGuardians(cur, id int, threshold int, guardians ...address)`                             | 仅 owner | 替换守护人名单与阈值                                     | 仅 `ACTIVE`；校验规则同 `CreateVault`                                                                   |
| `SetBackup(cur, id int, a address)`                                                          | 仅 owner | 替换备用地址                                         | 仅 `ACTIVE`；非零地址                                                                                  |
| `RequestRecovery(cur, id int)`                                                               | 任何人     | 开启恢复窗口，清空票数                                    | 仅 `ACTIVE`                                                                                       |
| `Vote(cur, id int)`                                                                          | 仅守护人    | 投一票                                            | 仅 `RECOVERING`；须在名单内；每人一票；票数达 M 后拒绝新票                                                            |
| `CancelRecovery(cur, id int)`                                                                | 仅 owner | 一票否决，回到 `ACTIVE`，票数清零                          | 仅 `RECOVERING`；任何时刻可调                                                                            |
| `Execute(cur, id int)`                                                                       | 任何人     | 把 `Balance` 付给 `BackupAddr`，所有权移交 `BackupAddr` | `RECOVERING`；票数 ≥ M；`now >= RequestedAt + WindowSecs`                                            |

`Execute` 允许任何人调用是有意为之，且不产生任何权限增量：目的地已锁死、阈值与窗口已满足、主人已经放弃了否决。反过来，如果限定调用者，已经投过票的守护人还得再发一笔交易来收尾。

**为什么 `guardians` 是变参、而且必须排在最后。** 这不是风格选择。`MsgCall` 的参数转换只支持原生类型与 `[]byte`，`[]address` 形式会直接以 `unexpected slice type in contract arg` 失败——也就是说，写成 `[]address` 的函数链上逻辑正确，但用户用 `gnokey` 和 gnoweb 都调不动。改成变参后，重复传入的 `-args` 正好对应变参列表：

```
gnokey maketx call <key> \
  -pkgpath gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault -func CreateVault \
  -args 2 -args <backup-address> -args 7200 \
  -args <guardian-1> -args <guardian-2> -args <guardian-3>
```

读作：阈值 2、备用地址、窗口 2 小时（7200 秒）、守护人三人。变参必须是最后一个参数，所以守护人列表排在末尾。该结论已在本机链上实测，记录见 `OPEN-QUESTIONS.md` F12 / F13。

**为什么窗口取 2 小时，而不是 72 小时。** 这是 2026-11-27 的一次改动，原文把 72 小时当作默认值。要改的不是代码——窗口自始就是每库参数（`3600 <= windowSecs <= 2592000`），协议不设默认值——而是文档里的推荐值与演示取值：

- **在测试网上，这个参数的作用是「让人看见完整流程」，不是保护真实资产。** 恢复流程的结局是 `Execute`，而它必须等窗口期满。onyx 不接受伪造时间，窗口只能真等；72 小时意味着评审打开链接之后，任何人在当次评审里都看不到移交那一步，演示视频也拍不出来。
- **下限是 1 小时（D2），取 2 小时是留一档余量。** 贴着下限设 1 小时会把录像时机卡在边界上：一次重试或一次区块延迟就越界，得重新发起恢复再等一小时。
- **主网仍建议 24–72 小时。** 窗口的真正作用是在主人还有钥匙时给他留出反应时间，而主人可能正在睡觉、出差或离线。2 小时只在「有人在旁边盯着演示」这个前提下够用，不要把它带进主网配置。
- **改动没有触碰任何约束。** 区间、状态机、`Execute` 的可执行条件全部不变；已建金库的窗口在创建时定死、之后不可改（§3「有意省略」），所以链上已有的 72 小时金库不会因为这次改动而变化。

**为什么 `threshold` 是参数，而不是按人数推导的公式。** 多数派、`2/3`、`n-1` 这三种常见公式在 n=3 上全部等于 2，而 2-of-3 正是实际会用的配置——公式在最有用的地方不产生任何收益。差异只出现在边缘：n=2 时多数派要求全票，任一守护人失联即永久死锁；n=5 时 `2/3 = 4`，门槛高到形同不可用。阈值该偏向「抗串通」还是「不能卡死」，取决于主人选的是谁当守护人，这个判断只能由他自己下。合约只保证两件事：区间合法，以及阈值不能脱离名单单独修改（没有 `SetThreshold`，只能随名单在同一次调用里提交）。

代价同样说清楚：`threshold = 1` 且守护人多于一个时，其余守护人是冗余的——单人即可发起并投票，只有窗口期内的 `CancelRecovery` 能拦。这是单点信任，我们不推荐它作为默认配置，但也不替用户禁掉：`1-of-3` 只为留一条后门本身是正当用法。详见 `OPEN-QUESTIONS.md` D8。

**为什么「加守护人」单独有入口，「删守护人」没有。** 加人是高频操作：家人、朋友的地址往往陆续才拿得到，而 `SetGuardians` 要求一次交齐整份名单——中途加一个人就得重抄全部地址，抄错一个就是一次永久性配置错误。而且加人可以安全地单独做：它只让 N 变大、M 不动，`threshold <= N` 依然成立，只会让「凑得满票」更容易，绝不会更难。删除则相反，把 N 减到低于 M 就是一次永久死锁，必须与新的阈值一起提交，所以只走 `SetGuardians`。一条已知副作用：原本 `M == N` 的全票配置，加人之后会变成「容错一人」，这是你自己点下这一笔的结果，文档只能把语义说清楚。

### 有意省略的功能

以下都考虑过，在 v1 中明确不做。这是范围决策，不是遗漏。

- **GRC20 资产。** 状态面与测试矩阵翻倍。v1 只做 `ugnot`。
- **所有权转移。** owner 可以通过「恢复到新地址」完成迁移。单独的 `TransferOwnership` 只是同一件事的第二种做法。
- **守护人变更延迟生效。** 本协议不处理私钥被盗（见 §6.1），因此不存在「窃贼以 owner 身份换名单」这条路径，无需为此增加第二条时间锁和第二根状态轴。
- **可延长窗口。** 固定窗口让状态机保持单线。窗口长度在创建时一次设定，之后不可改。
- **私钥被盗后的防护。** 明确声明为范围外，理由见 §6.1。

---

## 4. 状态机

```
                     RequestRecovery（任何人）
      ┌───────────┐ ────────────────────────────────► ┌─────────────┐
      │  ACTIVE   │                                    │ RECOVERING  │
      └───────────┘ ◄──────────────────────────────── └─────────────┘
           ▲          CancelRecovery（仅 owner）               │
           │                                                   │
           │      Execute（任何人；票满 + 窗口期满）             │
           └───────────────────────────────────────────────────┘
                 资产 → BackupAddr，所有权 → BackupAddr，
                 清空守护人，清空票数，Balance 归零
```

**ACTIVE** —— 正常状态。owner 可以存款、取款、更换守护人、更换备用地址。`RequestRecovery` 是唯一出口。

**RECOVERING** —— 记录 `Requestor` 与 `RequestedAt`，清空 `Votes`。owner 仍可否决、仍可存款。守护人名单、阈值、备用地址**全部冻结**——恢复过程不能中途改写自己的规则。

可执行条件是合取，绝不允许单边成立：

```
len(Votes) >= Threshold  AND  now >= RequestedAt + WindowSecs
```

因为整个窗口期内名单被冻结，「票数够了但名单在下面被换了」不是一个可达状态。这正是让状态机可以靠阅读而非靠论证来证明的原因。

---

## 5. 数据模型

```gno
// Vault 为 /r/-declared 类型，任何公开边界都不以指针形式返回
type Vault struct {
    ID           int
    Owner        address    // 唯一持有否决权与取款权
    BackupAddr   address    // 恢复的唯一目的地
    Guardians    []address  // owner 管理，恢复期内冻结
    Threshold    int        // M
    WindowSecs   int64      // 窗口长度，创建时由 owner 设定（无默认值；演示取 2h）
    Balance      int64      // Deposit 记入，Withdraw/Execute 记出

    State        VaultState // ACTIVE | RECOVERING
    Requestor    address    // 仅用于展示，不携带权限
    RequestedAt  int64      // 窗口起点
    Votes        []address  // 已去重

    RecoveryCount   int     // 已完成恢复次数
    LastRecoveredAt int64   // 从未恢复则为 0
}
```

`Balance` 用内部 `int64` 记账，而不是持有 token 句柄。原因是：把 realm 类型值存进结构体或包级变量是被禁止的，暴露指向内部可变状态的指针同样被禁止。金库自己记账，永不导出账本指针。

这不只是风格选择。**同一个 realm 的所有 vault 共用一个 realm 地址**，所以 `banker.GetCoins(realmAddr)` 返回的是全部 vault 的合计，无法区分单个金库。内部账本是唯一正确做法。

---

## 6. 适用边界——本协议解决什么，不解决什么

### 6.1 问题域：只处理「进不去」，不处理「被偷」

GuardianVault 针对的故障是**私钥丢失或不可访问**：助记词没抄、硬盘坏了、忘了放在哪、设备进水。
这一类故障有共同特征——**没有对手**。没有人拿着你的钥匙，只有你进不去。

把这一点定义清楚，直接决定了整个设计的方向：

| 故障类型 | 是否有对手 | 本协议是否处理 |
|---|---|---|
| 私钥丢失 / 遗忘 / 设备损坏 | 无对手 | **是，这是唯一的靶心场景** |
| 私钥被盗 / 被胁迫 | 有对手，且对手已持有 owner 权限 | 否，明确范围外 |
| 守护人串通作恶 | 有对手 | 是，由第①层目的地锁死挡住 |

把「被盗」划到范围外，不是回避，而是因为它在链上无解：所有权由私钥持有来定义，谁拿着私钥谁就是 owner。任何声称能防住 owner 私钥泄露的链上恢复方案，要么偷偷引入了托管方，要么依赖一条链下信任假设。

承认这一点，比假装覆盖它更诚实，也让设计不必为一个不可解的问题付出复杂度——这正是本协议坚持单一状态轴、拒绝延迟轮换的原因。

### 6.2 已知边界

| 情形 | 结果 | 说明 |
|---|---|---|
| **私钥丢失，手边没有任何设备** | 无法否决，恢复按守护人投票结果执行 | 这正是设计意图：钱回到你事先登记的备用地址 |
| **备用地址也丢了** | 恢复把钱送进一个无人控制的地址，按构造不可挽回 | 守护人是 owner 私钥的冗余，不是备用地址的冗余，两者必须分开保管 |
| **守护人串通** | 只能转到预先锁定的 `BackupAddr`，且任何人都能查到该地址在何时登记 | 串通得到的是一次「转给自己控制不了的地址」 |
| **守护人集体沉默** | 恢复失败，钱留在原地 | 沉默是安全的：不投票能阻止恢复，但偷不走 |
| **守护人集合过小** | 1-of-1 时没有冗余 | 下限设为 1 保证可用性；README 与界面均推荐 2-of-3 |
| **私钥被盗 / owner 被胁迫** | 对手即 owner，可换名单、换备用地址、直接取款 | 范围外，见 §6.1 |

---

## 7. 攻击路径测试矩阵

这是技术质量分的证据。每条测试断言的是：某个具体攻击路径必须 panic，或者某条合法路径必须成功。

下表 14 条全部已在 `guardianvault_test.gno` 中实现，`gno test -v` 可逐条核对。

| # | 测试                           | 断言                                               | 挡住了什么攻击      |
| - | ---------------------------- | ------------------------------------------------ | ------------ |
| 1 | `TestThresholdNotReached`    | M=2 只投 1 票时 `Execute` panic                      | 单个守护人独自行动    |
| 2 | `TestWindowNotElapsed`       | 票数达 M 但窗口未满时 `Execute` panic                     | 抢跑时间锁        |
| 3 | `TestOwnerCancel`            | 票满 M 后 owner 否决，再 `Execute` panic，票数归零           | 私钥仍在手上时的恶意恢复 |
| 4 | `TestNonGuardianVote`        | 名单外地址 `Vote` panic                               | 灌票           |
| 5 | `TestDuplicateVote`          | 同一守护人第二次投票 panic                                 | 虚增票数         |
| 6 | `TestMutateWhileRecovering`  | `RECOVERING` 期间 `SetGuardians`/`SetBackup` panic | 恢复途中改写规则     |
| 7 | `TestSpoofedCaller`          | 不存在任何接受调用者地址的入口，身份只来自 `cur.Previous()`           | 冒充守护人        |
| 8 | `TestFailedExecuteRollsBack` | `Execute` panic 后状态与余额完好                         | 半途完成的转账      |

在原清单 8 条之外补充：

| #  | 测试                              | 断言                                                                                        |
| -- | ------------------------------- | ----------------------------------------------------------------------------------------- |
| 9  | `TestInvalidParams`             | `threshold=0`、`threshold > len(guardians)`、守护人重复、`backup` 为零地址、`windowSecs` 低于下限，全部 panic |
| 10 | `TestWithdrawOwnerOnly`         | 非 owner 取款 panic；超额取款 panic                                                               |
| 11 | `TestExecuteHandsOverOwnership` | `Execute` 成功后 `Owner == BackupAddr`、`Balance == 0`、状态为 `ACTIVE`、守护人已清空                    |
| 12 | `TestAddGuardianOwnerOnly`      | 非 owner 追加 panic；重复地址 panic；`RECOVERING` 期间追加 panic；追加后 `Threshold` 不变、人数 +1               |
| 13 | `TestBalanceIsolation`          | 两个金库共存时余额互不影响；从 A 取款不动 B 的账；恢复 B 时只付 B 的余额（realm 合计 400 → 付 300 → 余 40）                 |
| 14 | `TestSecondRecovery`            | 首次恢复后新 owner 可重配名单与备份地址，第二轮恢复同样成功：`RecoveryCount == 2`、窗口边界仍生效、无上一轮残留               |

第 13、14 条针对的是另一类风险，与前面「单个金库被攻击」不同：**所有金库共用同一个 realm 地址**，链上余额只有一个合计值，因此记账一旦写到合计上，A 金库就能取走 B 金库的钱，而前 12 条测试每条只建一个金库，一条都不会失败。第 14 条则验证恢复后金库仍是可用的——如果重置后不可用，本协议对用户只成立一次，第二次丢失私钥就永久锁死。

第 9、11 条对应写本文档时发现的两个缺陷：未校验的 `windowSecs` 会静默使时间锁失效；重复的守护人地址会让阈值在数学上永远不可达，造成永久死锁。

**第 2 条测试的可行性已核实**（2026-11-27，源码级）：`testing` 包公开 `GetContext` / `SetContext`，`Context` 含可写的 `Time` 与 `Height` 字段，测试中可直接把时间推进 72 小时。不需要「把窗口设成几秒然后等待」这类退路。

---

## 8. Render 视图

gnoweb 直接渲染 Markdown，所以这个金库有界面，但没有前端。两屏都是线上真实输出。

**索引页**（`Render("")`）回答「有几个金库、各是什么状态、正在恢复的还剩多久」：

```
## Vaults

**2 vaults** · 2.5 GNOT locked · 1 recovering

| Vault | Owner | Balance | State | Recovery |
| --- | --- | --- | --- | --- |
| [#0](/r/g1rq…/vault:0) | `g1rq2w5m…xqx0` | 2 GNOT | Active | — |
| [#1](/r/g1rq…/vault:1) | `g1rq2w5m…xqx0` | 0.5 GNOT | Recovering | 1 of 2 votes · 59m left |
```

**详情页**（`Render("<id>")`）回答「谁在申请恢复、投了几票、还差几票、我能不能执行」：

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

四个具体决定：

| 决定 | 理由 |
|---|---|
| 余额同时给 GNOT 与 ugnot（`0.5 GNOT (500,000 ugnot)`） | 前者是人的单位，后者是链上真实数值，评委核对时不必心算 |
| 倒计时按距离取精度（`2d 3h` / `59m 39s`），并给出到期时刻 | 用户判断「还有多久能否决」只看这一行；固定精度会同时出现 `0h 59m` 这种噪声 |
| 状态标签用 `Active` / `Recovering` / `Unprotected` | 第三个专指「已被恢复、守护人已清空」，不把 `threshold 0 of 0` 直接摊给用户 |
| 「你能做什么」按角色列，不判断浏览者 | `Render` 拿不到调用者身份，无法个性化；按角色列是唯一诚实的写法 |

公开倒计时是产品本身，不是细节：任何人打开链接就能看见有人在申请恢复。丢了私钥但手边还有任意一台联网设备的主人，就能及时否决。

---

## 9. 当前状态

**已部署到 onyx-1 测试网并可访问。**

| 项 | 值 |
|---|---|
| Realm 路径 | `gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault` |
| 浏览地址 | <https://onyx.testnets.gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault> |
| 链上代码版本 | `0.2.0`（每个渲染页脚都显示 `Live code:`，可与仓库 commit 对齐） |
| 首次部署 | 2026-11-27，区块高度 1451853，gpao 审批通过后激活 |
| 链上演示数据 | 金库 #0（2 of 3，72 小时，2 GNOT）、#1（2 of 2，1 小时，0.5 GNOT，**恢复进行中**）、#2（2 of 3，**2 小时**，0.2 GNOT，§3 的推荐取值示例） |

代码状态：

- §3 的 10 个 crossing 函数全部实现，§4 状态机与 §5 不变量在位。
- 已在 **onyx-1 真实链上**验证：建库、存款、取款（资金确实划转到目标地址）、追加守护人；以及非 owner 改名单、重复守护人、恢复期间改名单、超额取款、重复投票、非守护人投票、窗口未到期执行 —— 每条都按预期 panic，文案与 §7 一致。
- 完整恢复流程（发起 → 满票 → 窗口到期 → 移交）在真实链上无法加速：窗口下限是 1 小时，测试网不接受伪造时间。该路径在单元测试中用 `testing.SetContext` 推进区块时间验证通过，不靠人肉等待。
- §7 的 14 条用例已全部落地为 `_test.gno`，加冒烟测试共 **15 条**，`gno test -v` 可逐条查看。其中第 13、14 条覆盖的是「多个金库共用 realm 地址」与「恢复后能否再用」，前 12 条各自只建一个金库，测不到这两类问题。
- 做过**变异验证**：分别去掉 `Vote` 的重复投票检查、`Execute` 的窗口检查、`Execute` 的恢复计数，以及让取款付错金库的余额，六条测试立刻失败（`TestDuplicateVote`、`TestWindowNotElapsed`、`TestFailedExecuteRollsBack`、`TestExecuteHandsOverOwnership`、`TestBalanceIsolation`、`TestSecondRecovery`），改回即恢复全绿。这说明这些测试确实在检验行为，而不是在复述实现。
- §8 的两个视图已在真实 gnoweb 上核对：表格、标题、代码段全部正常渲染，索引页的详情链接指向 `/r/<addr>/vault:<id>` 且返回 200。

**覆盖部署会重置 realm 状态**：`Execute`/`AddPackage` 的替换路径走 fresh-package 分支，旧 realm 对象被孤立（`keeper_inert.go` 注释原文 "orphans B's realm objects"），实测两次覆盖后 `vaults` 均归零。因此：

- 演示数据必须在**最后一次部署之后**创建，否则界面会是空的；
- 覆盖前已存入的 ugnot 仍留在 realm 地址上，但新代码里没有任何金库指向它，等于不可取回。这是 `private` 重部署权的固有代价，也是本项目把它定位为开发期机制、投稿后不再动用的原因。

## 10. 本地开发与部署

WSL 内（工具链 `gno v1.8.0`，与 `onyx-1` 同版本）：

```sh
gno fmt -w .
gno lint ./...
gno test ./...
gnodev .          # http://localhost:8888
```

部署到 onyx-1 用一步脚本，不用手拼命令：

```sh
sh scripts/deploy.sh --dry-run   # 只模拟，不广播
sh scripts/deploy.sh             # 首次部署
sh scripts/deploy.sh --update    # 覆盖已有包，链接不变
```

五条约束都是**在链上实测得出**的，不是照文档猜的 —— 违反任一条都会被链拒绝，且报错文案不直观：

1. **包路径只能是 `gno.land/r/<自己的地址>/<name>`。** onyx 自创世块起启用 `r/sys/names` 校验，`gno.land/r/dev/...` 这类公共前缀一律拒绝。
2. **包名必须等于路径最后一段。** 路径叫 `vault`，`package` 就必须是 `vault`，否则 `gno lint` 直接拦下。
3. **`gnomod.toml` 必须带 `private = true` 才能原地更新。** 链上没有 `updatepkg`；`sdk/vm/keeper.go:894` 的重部署判定是「只有 private 包允许被覆盖」，公开包上链即永久冻结。`private` 的语义仅限「谁可以重部署」，由部署者地址绑定：不限制任何人调用，也不限制源码读取。
4. **提交后包处于 inert 状态，要等 gpao 审批才激活。** 实测 25–60 秒；未激活期间旧版本继续对外服务，因此更新不会造成停机。这也是本项目把部署提前到 W3 的原因 —— 它依赖外部进程，不能押到截止前一天。
5. **覆盖部署会清空 realm 状态，不是热替换。** 替换路径重新运行 MemPackage 的 fresh-package 分支，旧 realm 对象被孤立，全局变量回到零值（`keeper_inert.go` 注释原文：`orphans B's realm objects`）。所以顺序必须是「先部署、后造演示数据」；反过来会得到一张空页面，而链上余额仍留在 realm 地址上无人可取。

另有一个容易踩的细节：`addpkg` 打包源目录时**不过滤 `_test.gno`**（`gnovm/pkg/gnolang/mempackage.go:744` 的注释就是 `// include all files.`）。直接指向仓库根目录会把测试文件一起上链，多付存储押金。`deploy.sh` 先复制出一个只含 `gnomod.toml` 与生产 `.gno` 的暂存目录，再打包。
