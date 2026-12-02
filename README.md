# metis-kali

给 DSH 渗透测试插件用的 Kali 容器镜像。

带 SSH，补了 `kali-linux-headless` 缺的常用工具，去掉了不安全的默认值。

**体积约 9.4GB（解压后）。磁盘至少留 20GB。**

---

## 快速开始

```bash
docker run -d --name metis-kali \
  --cap-add=NET_RAW --cap-add=NET_ADMIN \
  -e ALLOW_NO_CREDENTIAL=1 \
  ghcr.io/lambsouls/metis-kali:latest

# 验证
docker exec metis-kali nmap --version
```

不需要 SSH 时，`ALLOW_NO_CREDENTIAL=1` 是最省事的启动方式。

需要 SSH 就给它一个公钥：

```bash
docker run -d --name metis-kali \
  --cap-add=NET_RAW --cap-add=NET_ADMIN \
  -v ~/.ssh/id_ed25519.pub:/run/secrets/k:ro \
  -e SSH_PUBKEY_FILE=/run/secrets/k \
  -p 2222:22 \
  ghcr.io/lambsouls/metis-kali:latest

ssh -p 2222 root@<host>
```

---

## 镜像里有什么

| 类别 | 工具 |
|---|---|
| 扫描 | nmap、masscan、nikto、gobuster、ffuf、nuclei |
| 漏洞利用 | metasploit、exploitdb、sqlmap |
| 口令 | hydra、john、hashcat |
| 内网 | responder、impacket、netexec |
| 编译 | gcc、g++、make、gdb |
| 通用 | git、curl、jq、socat、netcat、tmux、vim、rlwrap、python3 |

`nuclei` 自带完整模板，开箱即用。

`kali-linux-headless` 元包**不含编译器、不含 netcat、不含 nuclei**，这些是额外补的。

---

## 网络能力

容器的网络能力取决于启动参数：

| 启动方式 | SYN 扫描 | 主机发现 | 二层/ARP |
|---|---|---|---|
| bridge + `--cap-add=NET_RAW` | ✅ | 用 `-PS` | ❌ |
| `--network=host`（Linux 宿主） | ✅ | ✅ | ✅ |
| `--network=host`（Docker Desktop） | ✅ | 用 `-PS` | ❌ |

**不要用 `--privileged`** —— 那等于把宿主机 root 一起交出去。
需要什么加什么：

```bash
--cap-add=NET_RAW       # SYN 扫描
--cap-add=NET_ADMIN     # 改路由、arp 欺骗
--device /dev/net/tun    # VPN
```

---

## 安全默认

镜像不带默认口令。启动时不给凭证会直接退出：

```
[metis-kali][FATAL] 没有检测到任何登录凭证。
```

三个选择：

```bash
# 1. 公钥（推荐）
-e SSH_PUBKEY_FILE=/run/secrets/authorized_key

# 2. 密码（仅内网/临时）
-e SSH_PASSWORD=<强口令>
# 弱口令 kali / password / root 会被拒绝

# 3. 不需要 SSH
-e ALLOW_NO_CREDENTIAL=1
```

SSH 默认只允许密钥登录，密码认证关闭。
主机密钥在启动时生成，不用镜像里固化的那一套。

---

## 构建

```bash
docker build -t metis-kali .
```

需要能访问 Docker Hub（基础镜像 `kalilinux/kali-rolling` 从那里拉）。

如果构建机访问不了 Docker Hub，可以先用镜像源拉好基础镜像再指定：

```bash
docker pull docker.m.daocloud.io/kalilinux/kali-rolling:latest
docker tag  docker.m.daocloud.io/kalilinux/kali-rolling:latest kali-base:rolling
docker build --build-arg KALI_BASE=kali-base --build-arg KALI_TAG=rolling -t metis-kali .
```

构建完可以跑验收脚本：

```bash
bash verify-image.sh metis-kali:latest
```

17 项检查，全过输出 `STATUS: OK`。

---

## 分层结构

改工具只需要重建第三层，不用重下上面的 8GB：

```
层1  apt 源 + 系统升级          ~1MB
层2  kali-linux-headless        ~6.8GB   ← 改工具不用碰
层3  补的工具                   ~350MB   ← 日常改这层
层4  运行时 + 安全基线          ~5MB
```

实测：在层 3 加一个包，重建耗时约 1 分钟。

---

## 配合 DSH 插件使用

本镜像默认配合 [dsh-metis-pentest](https://github.com/lambsouls/dsh-metis-pentest) 使用。
那个插件负责在服务器上部署这个容器、跑扫描、整理结果。

单独用也可以，就是个带工具的 Kali 容器。

---

## 文档

- **[AGENTS.md](AGENTS.md)** —— 给 AI 智能体的构建与部署指南（两条获取路径的取舍、决策依据、常见报错）
- 人类读者看这份 README 就够了

---

**踩过的坑** → [blog.lambsouls.cn](https://blog.lambsouls.cn)

**大肥鱼自己写的东西** → [motis.lambsouls.cn](https://motis.lambsouls.cn)

有需要自取，有问题开 Issue。
