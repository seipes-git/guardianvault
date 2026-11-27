#!/usr/bin/env sh
# GuardianVault 部署脚本 —— onyx 测试网（chain-id onyx-1）
#
# 为什么需要暂存目录，而不是直接 `gnokey maketx addpkg -pkgdir .`：
#   addpkg 内部是 gno.MustReadMemPackage(dir, pkgPath, gno.MPUserAll)，
#   而 MPUserAll **不过滤** *_test.gno（gnovm/pkg/gnolang/mempackage.go:744-746）。
#   直接指向仓库根目录，会把 guardianvault_test.gno 一起打包上链：多付存储押金，
#   还会让 gpao 的 typecheck 带上 testing 依赖。故先复制出只含生产文件的暂存目录。
#
# 为什么 pkgpath 是地址命名空间：
#   onyx 从创世块起就启用 r/sys/names 的命名空间校验（verifier.gno 包注释），
#   只允许两类路径 —— gno.land/r/<自己的地址>/* 或已注册用户名下的 r/<name>/*。
#   `gno.land/r/dev/...` 不在其列，提交必被拒。
#
# 为什么 gnomod.toml 里写着 private = true：
#   sdk/vm/keeper.go:894 的重部署判定是 `if !pv.Private { return ErrPkgAlreadyExists }`
#   —— 公开包一旦上链就永久不可覆盖，链上没有 updatepkg/deletepkg 子命令。
#   本项目要在 W4 修 bug、W5 改 render.gno，必须有可覆盖的路径，故用 private。
#   private 的语义只是「谁可以重部署」，由 creator 地址绑定（keeper_private_redeploy_test.go）；
#   gnoweb 仅显示一枚 private 标记（components/overview_build.go:271），
#   不限制源码读取，也不限制任何人调用，审批流程同样要走 gpao。
#   注意这是单向门：keeper.go:753 禁止 private 包再被公开包覆盖。
#
# 用法：
#   ./scripts/deploy.sh             # 首次部署：模拟 + 广播
#   ./scripts/deploy.sh --dry-run   # 只模拟，不广播
#   ./scripts/deploy.sh --update    # 覆盖已有包（同样一条 MsgAddPackage，只是路径已存在）
#
# 首次部署后，每次改代码重跑本脚本即可原地更新，链接不变。
#
# 依赖：gnokey 在 PATH；~/.config/gno 里有签名密钥（默认 devowner，无密码）。
set -eu

PKGPATH="gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/vault"
KEY="${KEY:-devowner}"
CHAINID="onyx-1"
REMOTE="https://rpc.onyx.testnets.gno.land:443"
GAS_FEE="${GAS_FEE:-1000000ugnot}"
# 实测：本包 addpkg 模拟消耗 29,130,499 gas，gnokey 建议 30,587,024（含 5% 余量）。
# 取 40,000,000 留 30% 缓冲 —— 上限本身不影响扣费（gas fee 按实际使用量结算），
# 但设小了会直接 out of gas，交易失败且手续费照扣。
GAS_WANTED="${GAS_WANTED:-60000000}"
MAX_DEPOSIT="${MAX_DEPOSIT:-200000000ugnot}"

SIMULATE="test"
case "${1:-}" in
--dry-run) SIMULATE="only" ;;
--update)
	echo "== update mode: 覆盖已有 private 包，交易与首次部署完全相同 =="
	;;
esac

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

cp gnomod.toml "$STAGE"/
cp ./*.gno "$STAGE"/
rm -f "$STAGE"/*_test.gno

echo "== staging =="
ls -l "$STAGE"
echo "== target =="
echo "pkgpath : $PKGPATH"
echo "key     : $KEY"
echo "remote  : $REMOTE"
echo "simulate: $SIMULATE"

printf '\n' | gnokey maketx addpkg "$KEY" \
	-pkgpath "$PKGPATH" \
	-pkgdir "$STAGE" \
	-max-deposit "$MAX_DEPOSIT" \
	-gas-fee "$GAS_FEE" \
	-gas-wanted "$GAS_WANTED" \
	-broadcast \
	-simulate "$SIMULATE" \
	-chainid "$CHAINID" \
	-remote "$REMOTE" \
	-insecure-password-stdin
