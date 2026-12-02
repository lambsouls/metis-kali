# 给智能体的构建与部署指南

这个文件是给 **AI 智能体**看的，不是给人看的。
如果你是人类读者，看 [README.md](README.md) 就够了。

---

## 这个镜像是干什么的

一个带 SSH 的 Kali 容器，用于在服务器上做端口扫描、服务识别、漏洞验证。

它解决的是「目标机器上没有渗透工具」这个问题：
在目标机器上起一个容器，容器里有 nmap / sqlite / hydra / netexec / nuclei 等工具，
通过 `docker exec` 在容器里跑命令，扫描结果不受宿主机环境影响。

---

## 两条获取路径

### A. 用已发布的镜像

```
docker pull ghcr.io/lambsouls/metis-kali:latest
```

**适合**：
- 需要快速开始
- 目标服务器的出网受限，但能访问镜像仓库
- 不需要修改镜像内容

**代价**：
- 依赖镜像仓库可达（ghcr.io）
- 拿到的是发布者构建的版本，不是你当前源码的状态

### B. 从源码构建

```
docker build -t metis-kali:local https://github.com/lambsouls/metis-kali.git#main
```

**适合**：
- 需要改镜像内容（加工具、改配置）
- 要可复现的构建（知道镜像里到底装了什么）
- 镜像仓库不可达，但目标服务器能访问 Docker Hub 和 GitHub

**代价**：
- 构建耗时与目标机器的 CPU / 磁盘 IO 强相关。弱机器上可能几十分钟到数小时
- 构建过程会占用较多磁盘（依赖包、分层缓存）和内存（apt/dpkg 并发解压）
- **需要目标服务器能访问 Docker Hub** —— Dockerfile 的 `FROM kalilinux/kali-rolling` 那一层从 Hub 拉
- 如果目标服务器访问不了 Docker Hub，构建会卡在最开始

---

## 决策前应该先做的事

**1. 读 Dockerfile 看它依赖什么**

关键看两处：

```dockerfile
ARG KALI_BASE=kalilinux/kali-rolling    # 基础镜像从哪来
ARG APT_MIRROR=mirrors.ustc.edu.cn      # 软件包从哪来
```

如果目标服务器访问不了 Docker Hub，第一条就是死路。

**2. 看目标机器的实际条件**

```bash
df -BG --output=avail /     # 磁盘可用空间
free -m                     # 内存可用
docker info                 # docker 是否可用
```

磁盘和内存够不够，取决于目标机器和你要构建的镜像。
Dockerfile 里每个 `RUN` 层的大小可以直接看出来，加起来就是需要的大致空间。

**3. 判断是否值得**

如果不改镜像内容，用发布好的镜像几乎总是更省事。
构建只在你需要"这个镜像里必须是我改的版本"时才值得。

---

## 容器跑起来之后

镜像的设计约定：

- SSH 默认只允许密钥登录，密码认证关闭
- 没有默认口令 —— 不支持凭证启动时会直接退出
- 支持 `-e ALLOW_NO_CREDENTIAL=1` 跳过凭证检查（仅用于不需要 SSH 的场景）
- 容器内 `nmap` 在 `PATH` 里，可以直接 `docker exec <name> nmap ...`

如果你只需要在里面跑命令，不需要 SSH，用 `ALLOW_NO_CREDENTIAL=1` 起容器最省事。

---

## 网络能力

容器的网络能力取决于启动参数：

| 启动方式 | SYN 扫描 | 主机发现 | 二层/ARP |
|---|---|---|---|
| 默认 bridge | 需 `--cap-add=NET_RAW` | 用 `-PS` | ❌ |
| `--network=host`（Linux 宿主） | ✅ | ✅ | ✅ |
| `--network=host`（Docker Desktop） | ✅ | 用 `-PS` | ❌ |
| `--privileged`（不推荐） | ✅ | ✅ | ✅ |

**`-PS` 是什么意思**：nmap 的 TCP SYN ping。在 bridge 网络下，默认的 `-sn`（ICMP）会产生大量假阳性
（把网关、广播地址都算成在线），`-PS` 靠 TCP 探测更准。

**为什么 Docker Desktop 的 host 模式也拿不到二层**：它的 "host" 指的是 WSL2 虚拟机，
不是 Windows 宿主机，二层帧到不了真实网卡。

---

## 权限建议

**不要用 `--privileged`**。它等于把宿主机 root 一起交出去。

需要什么加什么：

```bash
--cap-add=NET_RAW       # SYN 扫描、tcpdump
--cap-add=NET_ADMIN     # 改路由、arp 欺骗
--device /dev/net/tun    # VPN
```

---

## 镜像内容概览

基于 `kali-linux-headless`，额外补了编译器（gcc/g++/make）、`rlwrap`、`jq`、`nuclei`、
`netcat`、`nano`、`less`。

有替代品的工具没有装（比如 `feroxbuster` 用 `gobuster` 替、`subfinder` 用 `amass` 替），
为的是控制镜像体积。

具体装了哪些，看 Dockerfile 的层注释，或者起容器后 `command -v` 查。

---

## 常见问题

**构建卡在 `FROM kalilinux/kali-rolling`**
→ 目标服务器访问不了 Docker Hub。改用已发布镜像，或给服务器配 Docker 镜像源。

**构建报 `Unable to locate package`**
→ apt 源配错了。Kali 用的是 deb822 格式（`/etc/apt/sources.list.d/kali.sources`），
不是老的 `sources.list`。Dockerfile 里已经处理了。

**容器起来了但 `docker exec` 找不到 nmap**
→ 镜像不对。检查 `docker inspect <name> --format '{{.Config.Image}}'` 看用的是什么镜像。

**`docker exec` 很慢**
→ 每次 exec 有固定开销（Linux 约 170ms，Docker Desktop 约 250ms）。
需要跑多条命令时，把整个脚本作为一次 exec 送进去，别逐条发。
