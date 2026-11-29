#!/bin/sh
set -eu

reset='' cyan='' green='' yellow='' red=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
    reset=$(printf '\033[0m')
    cyan=$(printf '\033[36m')
    green=$(printf '\033[32m')
    yellow=$(printf '\033[33m')
    red=$(printf '\033[31m')
fi

step() { printf '\n%s%s%s\n' "$cyan" "$1" "$reset"; }
ok() { printf '      %s[成功]%s %s\n' "$green" "$reset" "$1"; }
die() { printf '%s[失败]%s %s\n' "$red" "$reset" "$1" >&2; exit 1; }

usage() {
    printf '%s\n' '用法：sh install-alpine-bbr-fq.sh [--yes] [--verbose] [网卡名]' \
        '自动识别出口网卡。--interactive 选择网卡并确认，--verbose 显示完整输出。'
}

run() {
    description=$1
    shift
    printf '      %s…\n' "$description"
    if output=$("$@" 2>&1); then
        if [ "$verbose" -eq 1 ] && [ -n "$output" ]; then
            printf '%s\n' "$output"
        fi
    else
        printf '%s\n' "$output" >&2
        die "$description 未完成。"
    fi
}

root_qdisc() {
    queues=$(tc qdisc show dev "$iface") || return 1
    printf '%s\n' "$queues" | awk '$1 == "qdisc" && $4 == "root" { print $2; exit }'
}

iface=''
assume_yes=1
interactive=0
verbose=0
for arg do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        -y|--yes) assume_yes=1 ;;
        --interactive) interactive=1 ;;
        -v|--verbose) verbose=1 ;;
        -*|'') usage >&2; die "无效参数：$arg" ;;
        *) [ -z "$iface" ] || die '只能指定一块网卡。'; iface=$arg ;;
    esac
done
if [ -z "$iface" ]; then
    iface=$(ip route show default 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}') || true
    if [ -z "$iface" ]; then
        iface=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1);exit}}') || true
    fi
fi
if [ "$interactive" -eq 1 ]; then
    [ -t 0 ] || die '--interactive 需要终端输入。'
    printf '\n可用网卡\n'
    ip link show
    printf '\n选择网卡 [%s]：' "${iface:-未识别}"
    IFS= read -r selection || die '无法读取输入。'
    iface=${selection:-$iface}
    assume_yes=0
fi
[ -n "$iface" ] || die '无法识别出口网卡，请手动指定网卡名。'

printf '%sAlpine BBR + FQ%s\n' "$cyan" "$reset"
printf '%s\n' '──────────────────────────────'

step '[1/5] 检查系统和当前配置'
if [ "$(id -u)" -ne 0 ] || [ ! -f /etc/alpine-release ]; then
    die '请在 Alpine Linux 上以 root 运行。'
fi

case "$iface" in
    .|..|lo|*[!a-zA-Z0-9_.:-]*) die "无效网卡名：$iface" ;;
esac
[ -d "/sys/class/net/$iface" ] || die "找不到网卡 $iface。"
if ! command -v rc-update >/dev/null 2>&1 || [ ! -x /etc/init.d/local ]; then
    die '此脚本需要 Alpine 的 OpenRC 和 local 服务。'
fi
printf "      Alpine：%s\n      内核：%s\n" "$(cat /etc/alpine-release)" "$(uname -r)"
ok "目标网卡：$iface"
printf '      TCP 拥塞控制：%s → bbr\n' "$(sysctl -n net.ipv4.tcp_congestion_control)"
printf '      默认队列规则：%s → fq\n' "$(sysctl -n net.core.default_qdisc)"
current_qdisc=''
if command -v tc >/dev/null 2>&1; then
    current_qdisc=$(root_qdisc) || die "无法读取 $iface 的根队列。"
elif [ -r "/sys/class/net/$iface/qdisc" ]; then
    IFS= read -r current_qdisc < "/sys/class/net/$iface/qdisc" || true
fi
printf '      %s 根队列：%s → fq\n' "$iface" "${current_qdisc:-未知}"
printf '      %s[注意]%s 将替换根队列并写入开机配置，现有流量整形规则可能随之移除。\n' "$yellow" "$reset"

if [ "$assume_yes" -eq 0 ]; then
    [ -t 0 ] || die '非交互运行时请使用 --yes 确认应用。'
    printf '\n      应用以上设置？[y/N] '
    if ! IFS= read -r answer; then
        answer=''
    fi
    case "$answer" in
        y|Y|yes|YES) ;;
        *) printf '      已取消。\n'; exit 0 ;;
    esac
fi

step '[2/5] 准备检查工具'
if command -v tc >/dev/null 2>&1; then
    ok 'tc 已可用'
else
    run '正在安装 iproute2-tc' apk add iproute2-tc
    ok 'iproute2-tc 已安装'
fi

step '[3/5] 应用 BBR 和 FQ'
modprobe tcp_bbr 2>/dev/null || true
modprobe sch_fq 2>/dev/null || true
run '设置默认队列规则' sysctl -w net.core.default_qdisc=fq
run '设置 TCP 拥塞控制' sysctl -w net.ipv4.tcp_congestion_control=bbr
if [ "$(root_qdisc)" = fq ]; then
    ok "$iface 已使用 fq"
else
    run "替换 $iface 根队列" tc qdisc replace dev "$iface" root fq
fi
ok '运行时设置已应用'

step '[4/5] 保存开机配置'
mkdir -p /etc/sysctl.d
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

# Apply the settings again after OpenRC brings up networking.
mkdir -p /etc/local.d
cat > /etc/local.d/alpine-bbr-fq.start <<EOF
#!/bin/sh
set -e
modprobe tcp_bbr 2>/dev/null || true
modprobe sch_fq 2>/dev/null || true
sysctl -p /etc/sysctl.d/99-bbr.conf
tc qdisc replace dev '$iface' root fq
EOF
chmod 755 /etc/local.d/alpine-bbr-fq.start
run '启用 OpenRC local 服务' rc-update add local default
ok '开机配置已保存'

step '[5/5] 验证结果'
bbr=$(sysctl -n net.ipv4.tcp_congestion_control)
default_qdisc=$(sysctl -n net.core.default_qdisc)
active_qdisc=$(root_qdisc) || die "无法验证 $iface 的根队列。"
if [ "$verbose" -eq 1 ]; then
    sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
    tc qdisc show dev "$iface"
fi
printf '      TCP 拥塞控制：%s\n' "$bbr"
printf '      默认队列规则：%s\n' "$default_qdisc"
printf '      %s 根队列：%s\n' "$iface" "${active_qdisc:-未知}"
[ "$bbr" = bbr ] && [ "$default_qdisc" = fq ] && [ "$active_qdisc" = fq ] ||
    die '当前配置与目标值不一致。'
printf '\n'
ok 'BBR + FQ 已生效'
