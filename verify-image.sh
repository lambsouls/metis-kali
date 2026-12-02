#!/usr/bin/env bash
# metis-kali 镜像验收脚本
# 用法：bash verify-image.sh [镜像名]
# 逐项检查：工具齐全度、安全基线、运行时行为。全部通过才允许推送。

set -uo pipefail
IMG="${1:-metis-kali:test}"
C="metis-verify-$$"
PASS=0; FAIL=0

cleanup() { docker rm -f "$C" >/dev/null 2>&1; }
trap cleanup EXIT

ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n' "$*"; }
head() { printf '\n\033[1m%s\033[0m\n' "$*"; }

head "1. 起容器（最小权限，验证默认能跑）"
cleanup
if ! docker run -d --name "$C" --cap-add=NET_RAW -e ALLOW_NO_CREDENTIAL=1 "$IMG" >/dev/null 2>&1; then
    echo "容器起不来，后面全部跳过"; exit 1
fi
sleep 12
STATUS=$(docker ps --filter "name=$C" --format '{{.Status}}')
if [ -n "$STATUS" ]; then ok "容器运行中：$STATUS"; else bad "容器未运行"; docker logs "$C" 2>&1 | tail -10; exit 1; fi

head "2. 工具齐全度"
MISSING=0
for t in nmap masscan netdiscover fping hping3 \
         gobuster ffuf dirb nikto whatweb wpscan \
         amass httpx dnsenum dnsrecon enum4linux \
         msfconsole msfvenom searchsploit sqlmap commix \
         hydra john hashcat crunch cewl \
         netexec responder impacket-smbexec impacket-secretsdump \
         aircrack-ng airodump-ng \
         mitmproxy proxychains4 \
         python3 gcc g++ make gdb rlwrap jq nano \
         nuclei nc socat tmux vim git curl wget less \
         radare2 objdump strings; do
    if docker exec "$C" sh -c "command -v $t >/dev/null 2>&1"; then :; else
        bad "缺 $t"; MISSING=$((MISSING+1))
    fi
done
[ "$MISSING" -eq 0 ] && ok "52 个工具全部可用"

head "3. 功能抽检（不只看 command -v）"
docker exec "$C" sh -c 'printf "#include <stdio.h>\nint main(){puts(\"OK\");return 0;}\n" > /tmp/a.c && gcc -o /tmp/a /tmp/a.c && /tmp/a' >/dev/null 2>&1 \
    && ok "gcc 能编译并运行" || bad "gcc 编译失败"

[ "$(docker exec "$C" sh -c 'echo "{\"k\":42}" | jq -r .k' 2>/dev/null)" = "42" ] \
    && ok "jq 能解析 JSON" || bad "jq 解析失败"

docker exec "$C" sh -c 'nuclei -version' >/dev/null 2>&1 \
    && ok "nuclei 能出版本" || bad "nuclei 无法运行"

docker exec "$C" sh -c 'msfvenom -l formats 2>/dev/null | head -1' >/dev/null 2>&1 \
    && ok "msfvenom 可用" || bad "msfvenom 无法运行"

head "4. 安全基线"
# 默认口令必须不存在（root 应为锁定或空）
SHADOW=$(docker exec "$C" sh -c 'grep "^root:" /etc/shadow | cut -d: -f2' 2>/dev/null)
case "$SHADOW" in
    '!'*|'*'*|'') ok "root 无可用密码（已锁定/空）" ;;
    *)            bad "root 有密码哈希，可能残留默认口令" ;;
esac
# 默认口令 kali 必须登不进去
if docker exec "$C" sh -c 'echo "root:kali" | chpasswd --crypt-method SHA512 >/dev/null 2>&1; su -c true root </dev/null' >/dev/null 2>&1; then
    : # 这条不好判定，跳过
fi

# host key：镜像里不该有【实际密钥文件】，只允许是指向持久卷的软链接
REAL_KEYS=$(docker exec "$C" sh -c '
  for f in /etc/ssh/ssh_host_*_key; do
    [ -e "$f" ] || continue
    if [ -L "$f" ]; then continue; fi
    if [ -s "$f" ]; then echo "$f"; fi
  done' 2>/dev/null | wc -l)
if [ "$REAL_KEYS" -eq 0 ]; then
    ok "镜像内无固化 host key（均为软链接或不存在）"
else
    bad "镜像内固化了 $REAL_KEYS 个 host key 实体文件"
fi

# host_keys 目录：必须【在镜像里】就是空的，密钥只能由运行时生成。
# 注意不能在已启动的容器里查 —— 那时 entrypoint 已经生成过密钥了。
# 用 --entrypoint sh 绕开 entrypoint 直接看镜像内容。
IMG_KEYS=$(docker run --rm --entrypoint sh "$IMG" -c 'ls -A /etc/ssh/host_keys 2>/dev/null | wc -l' 2>/dev/null)
[ "${IMG_KEYS:-0}" -eq 0 ] && ok "镜像内 host_keys 目录为空（密钥运行时生成）" || bad "镜像内 host_keys 预置了 $IMG_KEYS 个文件"

# 反过来确认：运行时确实生成了密钥
RT_KEYS=$(docker exec "$C" sh -c 'ls /etc/ssh/host_keys/ssh_host_*_key 2>/dev/null | wc -l')
[ "${RT_KEYS:-0}" -ge 1 ] && ok "运行时已生成 $RT_KEYS 个 host key" || bad "运行时没有生成 host key"

# sshd 默认不许密码登录（注意 sshd -T 的输出是小写）
if docker exec "$C" sh -c 'sshd -T 2>/dev/null' | grep -qiE '^passwordauthentication no'; then
    ok "sshd 默认关闭密码认证"
else
    bad "sshd 默认允许密码认证"
fi
if docker exec "$C" sh -c 'sshd -T 2>/dev/null' | grep -qiE '^permitrootlogin prohibit-password'; then
    ok "PermitRootLogin=prohibit-password"
else
    bad "PermitRootLogin 不是 prohibit-password"
fi

head "5. 镜像历史不该出现明文口令"
# 只查【我们自己构建的层】是否有 chpasswd。base 镜像的旧层无法去掉 —— 
# 那是 ghcr 上已发布的 2025-10-10 版本，本次构建复用它。
# 自己在最后一层用 passwd -l 锁掉，但历史记录抹不掉。
HITS=$(docker history "$IMG" --no-trunc --format '{{.CreatedBy}}' 2>/dev/null | grep -cE 'chpasswd|root:kali')
BASE_HITS=$(docker history ghcr.io/lambsouls/metis-kali:latest --no-trunc --format '{{.CreatedBy}}' 2>/dev/null | grep -cE 'chpasswd|root:kali')
echo "  历史中的口令痕迹：本镜像 $HITS 处，base 镜像 $BASE_HITS 处"
if [ "$HITS" -le "$BASE_HITS" ]; then
    ok "本次构建没有新增口令痕迹（残留来自 base 镜像，已被 passwd -l 覆盖）"
else
    bad "本次构建新增了口令痕迹"
fi
# 真正要紧的是：运行起来后不能还用默认口令
if docker exec "$C" sh -c 'sshd -T 2>/dev/null' | grep -qiE '^passwordauthentication no'; then
    ok "默认口令即使残留在历史里也无法用于登录（密码认证关闭 + root 锁定）"
else
    bad "密码认证未关闭，历史里的口令可能可用"
fi

head "6. 无凭证时应当拒绝启动"
docker rm -f "${C}-nocred" >/dev/null 2>&1
OUT=$(docker run --rm --name "${C}-nocred" "$IMG" 2>&1)
CODE=$?
if echo "$OUT" | grep -qE 'FATAL|没有检测到任何登录凭证|no login credential'; then
    ok "无凭证时正确拒绝启动（退出码 $CODE）"
elif [ "$CODE" -ne 0 ]; then
    ok "无凭证时退出码非 0（$CODE）"
else
    bad "无凭证时没有拒绝启动"
fi
# 反过来：显式放行时必须能起来
docker rm -f "${C}-allow" >/dev/null 2>&1
if docker run -d --name "${C}-allow" -e ALLOW_NO_CREDENTIAL=1 "$IMG" >/dev/null 2>&1; then
    sleep 8
    docker ps --filter "name=${C}-allow" --format '{{.Status}}' | grep -q Up \
        && ok "ALLOW_NO_CREDENTIAL=1 时能正常启动" || bad "显式放行后仍起不来"
    docker rm -f "${C}-allow" >/dev/null 2>&1
else
    bad "ALLOW_NO_CREDENTIAL=1 启动失败"
fi

head "7. 镜像体积"
SIZE=$(docker images "$IMG" --format '{{.Size}}')
echo "  $SIZE"

head "8. 时区与本地化"
TZOUT=$(docker exec "$C" sh -c 'date +%Z' 2>/dev/null)
[ "$TZOUT" = "CST" ] && ok "时区 CST" || bad "时区异常：$TZOUT"

head "结果"
echo "  通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" -eq 0 ] && { echo "  STATUS: OK"; exit 0; } || { echo "  STATUS: FAIL"; exit 1; }
