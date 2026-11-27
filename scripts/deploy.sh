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
# 用法：
#   ./scripts/deploy.sh             # 模拟 + 广播
#   ./scripts/deploy.sh --dry-run   # 只模拟，不广播
#
# 依赖：gnokey 在 PATH；~/.config/gno 里有签名密钥（默认 devowner，无密码）。
set -eu

PKGPATH="gno.land/r/g1rq2w5mqrlw8lnjlnsqcwf4kxejs2jxqgplxqx0/guardianvault"
KEY="${KEY:-devowner}"
CHAINID="onyx-1"
REMOTE="https://rpc.onyx.testnets.gno.land:443"
GAS_FEE="${GAS_FEE:-1000000ugnot}"
GAS_WANTED="${GAS_WANTED:-30000000}"
MAX_DEPOSIT="${MAX_DEPOSIT:-200000000ugnot}"

SIMULATE="test"
if [ "${1:-}" = "--dry-run" ]; then
	SIMULATE="only"
fi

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
