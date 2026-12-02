###############################################################################
# metis-kali —— 给 kali-metis / dsh-metis-pentest 用的 Kali 容器
#
# ── 这一版相对 2025-10-10 原版 ───────────────────────────────────────────────
#
#   【分层重构】原版把 8.58GB 全压在一个 RUN 里，改一个包要重下整层。
#   现在拆成 4 层，日常加工具只重建第 3 层（约 650MB）。
#
#   【功能】补 headless 缺的 8 个关键工具（详见层 3 注释）
#   【安全】去默认口令 / host key 运行时生成 / sshd 默认只允许密钥
#   【工程】时区 + 中文本地化 + healthcheck + dumb-init
#
# ── 构建 ────────────────────────────────────────────────────────────────────
#   docker build -t metis-kali .
#   bash verify-image.sh metis-kali:latest      # 17 项验收
#
#   构建机需能访问 Docker Hub。国内可用镜像源：
#     docker pull docker.m.daocloud.io/kalilinux/kali-rolling:latest
#     docker tag  docker.m.daocloud.io/kalilinux/kali-rolling:latest kali-base:rolling
#     docker build --build-arg KALI_BASE=kali-base --build-arg KALI_TAG=rolling .
###############################################################################

ARG KALI_BASE=kalilinux/kali-rolling
ARG KALI_TAG=latest
# 可选：传 digest 钉死版本（rolling 发行版不钉 = 每次构建内容都不同）
#   docker buildx imagetools inspect kalilinux/kali-rolling
#   docker build --build-arg KALI_DIGEST=@sha256:xxxx .
# 留空则只用 tag。注意 digest 与 tag 同时存在时格式是 name:tag@digest。
ARG KALI_DIGEST=

FROM ${KALI_BASE}:${KALI_TAG}${KALI_DIGEST}

LABEL org.opencontainers.image.title="metis-kali" \
      org.opencontainers.image.description="Kali headless image for kali-metis / dsh-metis-pentest: toolset completed, insecure defaults removed" \
      org.opencontainers.image.source="https://github.com/lambsouls/metis-kali" \
      org.opencontainers.image.licenses="MIT"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ─────────────────────────────────────────────────────────────────────────────
# 层 1：apt 源 + 系统更新（~50MB）
# 只有换镜像源或升级基线时才重建
#
# ⚠️ Kali 用的是 deb822 格式（/etc/apt/sources.list.d/kali.sources），
#    不是老的 /etc/apt/sources.list。而且默认源 http.kali.org 是个重定向器，
#    会 302 到随机镜像 —— 其中 mirrors.neusoft.edu.cn 已经解析不了，
#    导致 apt 在构建中途 exit 100（2026-12-01 实测踩到）。
#    所以必须【同时】清掉旧的 .sources 文件，只留我们自己指定的单一镜像源。
#
# ⚠️ 用 http 而不是 https：2026-12-01 实测，本机对多个国内镜像的 https
#    都报 certificate verify failed（ustc / tuna / aliyun 全中），
#    索引拉不下来，apt-cache 只剩 base 镜像自带的 80 个包。
#    http 正常，72972 个包全在。Kali 包本身有 GPG 签名校验（Signed-By），
#    传输层走 http 不影响包完整性。
# ─────────────────────────────────────────────────────────────────────────────
ARG APT_MIRROR=mirrors.ustc.edu.cn
RUN set -eux; \
    rm -f /etc/apt/sources.list.d/kali.sources /etc/apt/sources.list.d/*.list; \
    : > /etc/apt/sources.list; \
    printf '%s\n' \
        'Types: deb deb-src' \
        "URIs: http://${APT_MIRROR}/kali/" \
        'Suites: kali-rolling' \
        'Components: main contrib non-free non-free-firmware' \
        'Signed-By: /usr/share/keyrings/kali-archive-keyring.gpg' \
        > /etc/apt/sources.list.d/kali-rolling.sources; \
    apt-get update -o Acquire::Retries=5; \
    # 自检：包索引必须真的拉下来了，否则后面 install 会以「Unable to locate package」失败
    CNT=$(apt-cache pkgnames | wc -l); \
    echo "包索引总数: ${CNT}"; \
    [ "${CNT}" -gt 10000 ] || { echo "FATAL: 包索引只有 ${CNT} 个，apt 源不可用"; exit 1; }; \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
        -o Dpkg::Options::=--force-confold \
        -o Acquire::Retries=5; \
    rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# 层 2：Kali 工具集主体（~8.5GB，最大的一层）
# 只有升级 Kali 或换源时才重建。改工具不要动这一层。
# ─────────────────────────────────────────────────────────────────────────────
RUN set -eux; \
    apt-get update -o Acquire::Retries=5; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        -o Acquire::Retries=5 \
        kali-linux-headless; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# 层 3：headless 缺的工具（~650MB）
# ★ 日常最可能改的就是这一层 —— 加工具改这里，不动上面 8.5GB
#
# 补什么（实测：headless 元包确实不含这些）
#   build-essential  gcc/g++/make —— 编译 exp。headless 完全不含编译器
#   gdb              调试崩溃 / pwn
#   rlwrap           msfconsole 的上下键历史与 Tab 补全
#   jq               JSON 处理（nmap xml→json、API 响应）
#   nuclei           模板化扫描，包内自带 14484 个模板
#   nano / less      原版只有 vim，连分页工具都没有
#   netcat-traditional  反弹 shell（原版没有 nc）
#
# 不补什么（有替代，省约 2GB）
#   rustscan      → nmap -T4
#   feroxbuster   → gobuster（已有）
#   dirsearch     → gobuster
#   subfinder     → amass（已有）
#   katana        → httpx（已有）
#   medusa        → hydra（已有）
#   hcxdumptool   → aircrack-ng（已有；容器无无线网卡本来也用不上）
#   chisel        → socat / ssh -L
#   burpsuite     → 700MB GUI，容器无 X；抓包用 mitmproxy（已有）
#   gau           → Kali 源里没有这个包
# ─────────────────────────────────────────────────────────────────────────────
RUN set -eux; \
    apt-get update -o Acquire::Retries=5; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        -o Acquire::Retries=5 \
        build-essential gcc g++ make gdb \
        rlwrap jq nano less \
        nuclei \
        netcat-traditional socat \
        curl wget ca-certificates git \
        procps psmisc iproute2 iputils-ping dnsutils whois \
        tmux screen vim \
        locales tzdata \
        ; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# 层 4：运行时 + 安全基线（~20MB）
#
# ⚠️ 刻意做三件事（原版都没做）：
#   ① root 口令锁定 —— 原版烘焙了 root:kali
#   ② 删掉固化 host key —— 原版构建时生成，所有实例共用同一套
#   ③ 重写 sshd 配置为安全默认 —— 原版 PermitRootLogin yes + 密码认证开
# ─────────────────────────────────────────────────────────────────────────────
RUN set -eux; \
    apt-get update -o Acquire::Retries=5; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        -o Acquire::Retries=5 \
        openssh-server openssh-client dumb-init procps; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*; \
    passwd -l root >/dev/null 2>&1 || true; \
    rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub; \
    mkdir -p /var/run/sshd /run/sshd /root/.ssh /loot /etc/ssh/host_keys; \
    chmod 700 /root/.ssh /etc/ssh/host_keys; \
    printf '%s\n' \
        'Include /etc/ssh/sshd_config.d/*.conf' \
        'Port 22' \
        'AddressFamily any' \
        'PermitRootLogin prohibit-password' \
        'PubkeyAuthentication yes' \
        'PasswordAuthentication no' \
        'KbdInteractiveAuthentication no' \
        'UsePAM yes' \
        'X11Forwarding no' \
        'AllowTcpForwarding yes' \
        'GatewayPorts no' \
        'ClientAliveInterval 60' \
        'ClientAliveCountMax 3' \
        'MaxAuthTries 6' \
        'MaxSessions 10' \
        'LogLevel VERBOSE' \
        'PrintMotd no' \
        'AcceptEnv LANG LC_* COLORTERM NO_COLOR TERM' \
        'Subsystem sftp /usr/lib/openssh/sftp-server' \
        > /etc/ssh/sshd_config; \
    rm -rf /etc/ssh/sshd_config.d/*

# 中文本地化 + 时区（原版是 UTC，看日志差 8 小时）
RUN set -eux; \
    sed -i 's/^# *\(zh_CN.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true; \
    locale-gen 2>/dev/null || true; \
    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime; \
    echo 'Asia/Shanghai' > /etc/timezone

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Shanghai \
    TERM=xterm-256color

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod 0755 /usr/local/bin/docker-entrypoint.sh

# 只声明数据目录；host key 与 .ssh 交给 compose 挂卷
VOLUME ["/loot"]
WORKDIR /root

EXPOSE 22

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD pgrep -x sshd >/dev/null || exit 1

ENTRYPOINT ["/usr/bin/dumb-init", "--", "/usr/local/bin/docker-entrypoint.sh"]
CMD ["/usr/sbin/sshd", "-D", "-e"]
