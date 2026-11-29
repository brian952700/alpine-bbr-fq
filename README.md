# Alpine BBR + fq

在使用 OpenRC 的 Alpine Linux 上启用 BBR 和 fq。自动识别默认路由对应的出口网卡，也可以手动指定。

## 一键安装

以 root 执行，自动识别网卡并直接应用。

```sh
wget -O /tmp/install-alpine-bbr-fq.sh https://raw.githubusercontent.com/brian952700/alpine-bbr-fq/main/install-alpine-bbr-fq.sh && sh /tmp/install-alpine-bbr-fq.sh
```

[下载安装脚本](https://raw.githubusercontent.com/brian952700/alpine-bbr-fq/main/install-alpine-bbr-fq.sh)

## 交互模式和参数

交互模式列出网卡，允许修改自动识别的选择，展示当前配置后确认应用。

```sh
sh install-alpine-bbr-fq.sh --interactive
```

手动指定网卡并显示完整命令输出。

```sh
sh install-alpine-bbr-fq.sh --verbose ens3
```

支持 `--help` 查看用法和 `--yes` 兼容自动化调用。默认直接执行，交互确认仅在 `--interactive` 模式启用。

## 输出和验证

安装过程按五个步骤分行显示。蓝色显示步骤，绿色显示成功，黄色显示注意事项，红色显示失败原因。默认收起命令输出，失败时显示具体错误。非终端输出、TERM=dumb 或设置 NO_COLOR 时自动关闭颜色。

脚本显示 Alpine 和内核版本、目标网卡、当前算法和队列。已使用 fq 的根队列会跳过替换。最终检查 BBR、默认队列和网卡实际根队列。

脚本按需安装 iproute2-tc，保存 /etc/sysctl.d/99-bbr.conf，并通过 /etc/local.d/alpine-bbr-fq.start 和 OpenRC local 服务在开机时重新应用配置。替换根队列会移除目标网卡已有的流量整形规则。

重启后执行以下命令，将 eth0 换成实际网卡名。

```sh
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
tc qdisc show dev eth0
rc-update show default
```

预期显示 bbr、fq、以 qdisc fq 开头的根队列，以及 default 运行级别中的 local 服务。

当前需要支持 BBR 和 fq 的宿主机内核与网络管理权限。容器权限不足、内核不支持或网卡无法识别时会显示错误并退出。
