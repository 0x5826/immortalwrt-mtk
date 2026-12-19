#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Copyright (C) 2022 MediaTek Inc.
# Adapted for ImmortalWrt/OpenWrt (firewall4 owns nftables flowtable).

OPTIMIZED_FOR="$1"
CPU_LIST=$(sed -n '1p' /proc/interrupts)
NUM_OF_CPU=0
for i in $CPU_LIST; do
	NUM_OF_CPU=$((NUM_OF_CPU + 1))
done
DEFAULT_RPS=0

. /lib/functions.sh

RPS_IF_LIST=""
WIFI_IF_LIST=""
NUM_WIFI_CARD=0
WIFI_RADIO1=0
WIFI_RADIO2=0
WIFI_RADIO3=0
WED_ENABLE=0
MT7988_WIFI_VIRQ_BALANCE=0

WIFI_MODULE_LIST='mt7915e mt7996e mt7999e'

sanitize_ifname()
{
	printf '%s' "$1" | sed 's/[^a-zA-Z0-9_]/_/g'
}

get_if_info()
{
	dbg2 "try to get all wifi and eth net interface."
	NET_IF_LIST=$(ls /sys/class/net 2>/dev/null)
	for vif in $NET_IF_LIST; do
		case "$vif" in
			eth*|lan*|wan*|sfp*|wlan*|phy*|*mld*)
				RPS_IF_LIST="$RPS_IF_LIST $vif"
				;;
		esac
	done
	dbg2 "RPS_IF_LIST = $RPS_IF_LIST"

	# Count physical Wi-Fi radios without failing on wired-only boards
	dbg2 "try to get wifi physical card num."
	if [ -d /sys/class/ieee80211 ]; then
		VIRTUAL_RADIO_LIST=$(ls -l /sys/class/ieee80211/ 2>/dev/null | \
			awk -F 'devices' 'NF > 1 {print $2}' | \
			awk -F 'phy' '{print $1}' | sort -u)
		for v in $VIRTUAL_RADIO_LIST; do
			NUM_WIFI_CARD=$((NUM_WIFI_CARD + 1))
			dbg2 "physical radio $v"
			case "$v" in
				*wmac*|*wbsys*|*18000000.wifi*|*platform*wifi*) WIFI_RADIO1=1 ;;
			esac
			case "$v" in
				*pci0000*) WIFI_RADIO2=1 ;;
			esac
			case "$v" in
				*pci0001*) WIFI_RADIO3=1 ;;
			esac
		done
	fi

	for v in $WIFI_MODULE_LIST; do
		if [ -f "/sys/module/$v/parameters/wed_enable" ]; then
			WED_ENABLE_LIST=$(cat "/sys/module/$v/parameters/wed_enable" 2>/dev/null)
			dbg2 "wed enable ori info $v $WED_ENABLE_LIST"
			if [ "$WED_ENABLE_LIST" = "Y" ]; then
				WED_ENABLE=1
			fi
		fi
	done
	dbg2 "NUM_WIFI_CARD = $NUM_WIFI_CARD"
	dbg2 "platform wifi enable = $WIFI_RADIO1"
	dbg2 "pcie1 wifi enable = $WIFI_RADIO2"
	dbg2 "pcie2 wifi enable = $WIFI_RADIO3"
	dbg2 "WED enable = $WED_ENABLE"
}

# $1: CPU#
# $2: irq list for added.
CPU_AFFINITY_ADD()
{
	eval CPU${1}_AFFINITY=\"\$CPU${1}_AFFINITY $2\"
}

# $1: CPU#
# $2: Interface name for added.
CPU_RPS_ADD()
{
	eval CPU${1}_RPS=\"\$CPU${1}_RPS $2\"
	dbg2 "CPU${1}_RPS=\"\$CPU${1}_RPS $2\""
}

MT7988()
{
	num_of_wifi="$1"
	DEFAULT_RPS=0

	# Physical IRQ# setting (Ethernet RSS enables 4 Rx rings + 1 Tx ring)
	eth_irq_rx0=221
	eth_irq_rx1=222
	eth_irq_rx2=223
	eth_irq_rx3=224
	eth_irq_tx=229

	for vif in $NET_IF_LIST; do
		case "$vif" in
			wlan*|phy*|*mld*)
				WIFI_IF_LIST="$WIFI_IF_LIST $vif"
				;;
		esac
	done
	dbg2 "WIFI_IF_LIST = $WIFI_IF_LIST"

	if [ "$num_of_wifi" = "0" ]; then
		CPU0_AFFINITY="$eth_irq_rx0 $eth_irq_tx"
		CPU1_AFFINITY="$eth_irq_rx1"
		CPU2_AFFINITY="$eth_irq_rx2"
		CPU3_AFFINITY="$eth_irq_rx3"

		CPU0_RPS=""
		CPU1_RPS=""
		CPU2_RPS=""
		CPU3_RPS=""
	else
		# Isolate Ethernet PDMA IRQs onto CPU2/CPU3 and reserve CPU0/CPU1 for Wi-Fi/WED
		CPU0_AFFINITY=""
		CPU1_AFFINITY=""
		CPU2_AFFINITY="$eth_irq_rx0 $eth_irq_rx1 $eth_irq_tx"
		CPU3_AFFINITY="$eth_irq_rx2 $eth_irq_rx3"
		MT7988_WIFI_VIRQ_BALANCE=1

		CPU0_RPS="$WIFI_IF_LIST"
		CPU1_RPS="$WIFI_IF_LIST"
		CPU2_RPS=""
		CPU3_RPS=""
	fi
	dbg2 "CPU0_AFFINITY = $CPU0_AFFINITY"
	dbg2 "CPU1_AFFINITY = $CPU1_AFFINITY"
	dbg2 "CPU2_AFFINITY = $CPU2_AFFINITY"
	dbg2 "CPU3_AFFINITY = $CPU3_AFFINITY"
}

MT7986()
{
	num_of_wifi="$1"
	DEFAULT_RPS=0

	# Physical IRQ# setting (Ethernet RSS enables 4 Rx rings + 1 Tx ring)
	eth_irq_rx0=221
	eth_irq_rx1=222
	eth_irq_rx2=223
	eth_irq_rx3=224
	eth_irq_tx=229
	wifi1_irq=""
	wifi2_irq=""
	wifi3_irq=""

	if [ "$WED_ENABLE" = "1" ]; then
		dbg2 "WED_ENABLE ON irq setting"
		[ "$WIFI_RADIO1" = "1" ] && wifi1_irq=238
		[ "$WIFI_RADIO2" = "1" ] && wifi2_irq=237
	else
		dbg2 "WED_ENABLE OFF irq setting"
		[ "$WIFI_RADIO1" = "1" ] && wifi1_irq=245
		[ "$WIFI_RADIO2" = "1" ] && wifi2_irq=246
	fi

	for vif in $NET_IF_LIST; do
		case "$vif" in
			wlan*|phy*|*mld*)
				WIFI_IF_LIST="$WIFI_IF_LIST $vif"
				;;
		esac
	done
	dbg2 "WIFI_IF_LIST = $WIFI_IF_LIST"

	if [ "$num_of_wifi" = "0" ]; then
		CPU0_AFFINITY="$eth_irq_rx0"
		CPU1_AFFINITY="$eth_irq_rx1 $eth_irq_tx"
		CPU2_AFFINITY="$eth_irq_rx2"
		CPU3_AFFINITY="$eth_irq_rx3"

		CPU0_RPS=""
		CPU1_RPS=""
		CPU2_RPS=""
		CPU3_RPS=""
	else
		CPU0_AFFINITY="$eth_irq_rx0"
		CPU1_AFFINITY="$eth_irq_rx1 $eth_irq_tx"
		CPU2_AFFINITY="$eth_irq_rx2 $wifi2_irq $wifi3_irq"
		CPU3_AFFINITY="$eth_irq_rx3 $wifi1_irq"

		CPU0_RPS="$WIFI_IF_LIST"
		CPU1_RPS="$WIFI_IF_LIST"
		CPU2_RPS="$WIFI_IF_LIST"
		CPU3_RPS="$WIFI_IF_LIST"
	fi
	dbg2 "CPU0_AFFINITY = $CPU0_AFFINITY"
	dbg2 "CPU1_AFFINITY = $CPU1_AFFINITY"
	dbg2 "CPU2_AFFINITY = $CPU2_AFFINITY"
	dbg2 "CPU3_AFFINITY = $CPU3_AFFINITY"
}

MT7981()
{
	num_of_wifi="$1"
	DEFAULT_RPS=0

	# Physical IRQ# setting
	eth_irq_rx=221
	eth_irq_tx=229
	wifi1_irq=""
	wifi2_irq=""
	wifi3_irq=""

	if [ "$WED_ENABLE" = "1" ]; then
		dbg2 "WED_ENABLE ON irq setting"
		[ "$WIFI_RADIO1" = "1" ] && wifi1_irq=237
	else
		dbg2 "WED_ENABLE OFF irq setting"
		[ "$WIFI_RADIO1" = "1" ] && wifi1_irq=245
	fi

	if [ "$num_of_wifi" = "0" ]; then
		CPU0_AFFINITY="$eth_irq_rx"
		CPU1_AFFINITY="$eth_irq_tx"

		CPU0_RPS="$RPS_IF_LIST"
		CPU1_RPS="$RPS_IF_LIST"
	else
		CPU0_AFFINITY="$wifi1_irq $wifi2_irq $wifi3_irq"
		CPU1_AFFINITY="$eth_irq_rx $eth_irq_tx"

		CPU0_RPS="$RPS_IF_LIST"
		CPU1_RPS="$RPS_IF_LIST"
	fi
	dbg2 "CPU0_AFFINITY = $CPU0_AFFINITY"
	dbg2 "CPU1_AFFINITY = $CPU1_AFFINITY"
}

MT7622()
{
	num_of_wifi="$1"
	DEFAULT_RPS=0

	# Physical IRQ# setting
	eth0_irq=224
	eth1_irq=225
	wifi1_irq=""
	wifi2_irq=""
	wifi3_irq=""

	[ "$WIFI_RADIO1" = "1" ] && wifi1_irq=211
	[ "$WIFI_RADIO2" = "1" ] && wifi2_irq=214
	[ "$WIFI_RADIO3" = "1" ] && wifi3_irq=215

	if [ "$num_of_wifi" = "0" ]; then
		CPU0_AFFINITY="$eth0_irq"
		CPU1_AFFINITY="$eth1_irq"

		CPU0_RPS="$RPS_IF_LIST"
		CPU1_RPS="$RPS_IF_LIST"
	else
		CPU0_AFFINITY="$wifi1_irq $wifi2_irq $wifi3_irq"
		CPU1_AFFINITY="$eth0_irq $eth1_irq"

		CPU0_RPS="$RPS_IF_LIST"
		CPU1_RPS="$RPS_IF_LIST"
	fi

	dbg2 "CPU0_AFFINITY = $CPU0_AFFINITY"
	dbg2 "CPU1_AFFINITY = $CPU1_AFFINITY"
}

setup_model()
{
	compat=""
	[ -r /proc/device-tree/compatible ] && \
		compat=$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null)
	board=$(board_name 2>/dev/null)
	num_of_wifi="$NUM_WIFI_CARD"

	case " $compat $board " in
		*mt7988*|*7988*|*bpi-r4*)
			dbg "setup_model: MT7988 NUM_WIFI_CARD=$num_of_wifi"
			MT7988 "$num_of_wifi"
			;;
		*mt7987*|*7987*)
			dbg "setup_model: MT7987 NUM_WIFI_CARD=$num_of_wifi"
			MT7988 "$num_of_wifi"
			;;
		*mt7986*|*7986*)
			dbg "setup_model: MT7986 NUM_WIFI_CARD=$num_of_wifi"
			MT7986 "$num_of_wifi"
			;;
		*mt7981*|*7981*)
			dbg "setup_model: MT7981 NUM_WIFI_CARD=$num_of_wifi"
			MT7981 "$num_of_wifi"
			;;
		*mt7622*|*7622*)
			dbg "setup_model: MT7622 NUM_WIFI_CARD=$num_of_wifi"
			MT7622 "$num_of_wifi"
			;;
		*)
			dbg "setup_model: unsupported board=$board compat=$compat"
			;;
	esac
}

get_virtual_irq()
{
	awk -v pos="$((NUM_OF_CPU + 3))" -v target="$1" '
		$1 ~ /^[0-9]+:$/ && $pos == target {
			sub(/:$/, "", $1)
			print $1
			exit
		}
	' /proc/interrupts
}

set_rps_cpu_bitmap()
{
	dbg2 "# Scan binding interfaces of each cpu"
	num=0
	while [ "$num" -lt "$NUM_OF_CPU" ]; do
		cpu_bit=$((1 << num))
		eval rps_list=\$CPU${num}_RPS
		dbg2 "# CPU$num: rps_list=$rps_list"
		for i in $rps_list; do
			var="${VAR_PREFIX}_$(sanitize_ifname "$i")"
			eval ifval=\$$var
			dbg2 "[var val before] \$$var=$ifval"
			if [ -z "$ifval" ]; then
				eval "$var=$cpu_bit"
			else
				eval "$var=$((ifval + cpu_bit))"
			fi
			eval ifval=\$$var
			dbg2 "[rps val after]$i=$ifval"
		done
		num=$((num + 1))
	done
}

# $1: The default rps value. If rps of the interface is not setup, set $1 to it
set_rps_cpus()
{
	dbg2 "# Setup rps of the interfaces, $RPS_IF_LIST."
	for i in $RPS_IF_LIST; do
		var="${VAR_PREFIX}_$(sanitize_ifname "$i")"
		eval cpu_map=\$$var
		rps_path="/sys/class/net/$i/queues/rx-0/rps_cpus"
		if [ -w "$rps_path" ]; then
			if [ -n "$cpu_map" ]; then
				cpu_map=$(printf '%x' "$cpu_map")
				dbg "echo $cpu_map > $rps_path"
				echo "$cpu_map" > "$rps_path" 2>/dev/null
			elif [ -n "$1" ]; then
				dbg "echo $1 > $rps_path"
				echo "$1" > "$rps_path" 2>/dev/null
			fi
		fi
	done
}

set_smp_affinity()
{
	dbg2 "# Setup affinity of each physical irq."
	num=0
	while [ "$num" -lt "$NUM_OF_CPU" ]; do
		eval smp_list=\$CPU${num}_AFFINITY
		cpu_hex=$(printf '%x' "$((1 << num))")
		for i in $smp_list; do
			virq=$(get_virtual_irq "$i")
			dbg2 "irq p2v $i --> $virq"
			if [ -n "$virq" ] && [ -w "/proc/irq/$virq/smp_affinity" ]; then
				dbg "echo $cpu_hex > /proc/irq/$virq/smp_affinity"
				echo "$cpu_hex" > "/proc/irq/$virq/smp_affinity" 2>/dev/null
			fi
		done
		num=$((num + 1))
	done

	# On MT7988/MT7987 with PCIe Wi-Fi/WED, balance dynamic MSI/WED IRQs across CPU0 and CPU1
	if [ "$MT7988_WIFI_VIRQ_BALANCE" = "1" ] && [ "$NUM_OF_CPU" -ge 2 ]; then
		idx=0
		wifi_virqs=$(awk '
			$1 ~ /^[0-9]+:$/ && ($0 ~ /mt7996|mt7915|mtk_wed|wed[0-9]/) {
				sub(/:$/, "", $1)
				print $1
			}
		' /proc/interrupts)
		for virq in $wifi_virqs; do
			cpu_hex=$(printf '%x' "$((1 << (idx % 2)))")
			if [ -w "/proc/irq/$virq/smp_affinity" ]; then
				dbg "echo $cpu_hex > /proc/irq/$virq/smp_affinity"
				echo "$cpu_hex" > "/proc/irq/$virq/smp_affinity" 2>/dev/null
			fi
			idx=$((idx + 1))
		done
	fi
}

# Improve SW path peak throughput by disabling the GRO fraglist feature.
disable_gro_fraglist()
{
	command -v ethtool >/dev/null 2>&1 || return 0

	for path in /sys/class/net/*; do
		iface=$(basename "$path")
		[ "$iface" = "lo" ] && continue

		if ethtool -k "$iface" 2>/dev/null | grep -q "rx-gro-list: on"; then
			ethtool -K "$iface" rx-gro-list off >/dev/null 2>&1
		fi
	done
}

if [ "$1" = "dbg" ]; then
	DBG=1
elif [ "$1" = "dbg2" ]; then
	DBG=2
else
	DBG=0
fi

# Usage: dbg "the output string"
dbg()
{
	if [ "$DBG" -ge "1" ]; then
		printf '%s\n' "$1"
	fi
}

# Usage: dbg2 "the output string"
dbg2()
{
	if [ "$DBG" -ge "2" ]; then
		printf '%s\n' "$1"
	fi
}

dbg "# RPS and AFFINITY Setting"
dbg "# NUM_OF_CPU=$NUM_OF_CPU"
VAR_PREFIX="autogen"
get_if_info
setup_model
set_rps_cpu_bitmap
set_rps_cpus "$DEFAULT_RPS"
set_smp_affinity
disable_gro_fraglist
#end of file
