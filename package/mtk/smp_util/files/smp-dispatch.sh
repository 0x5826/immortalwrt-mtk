#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Copyright (C) 2026 MediaTek Inc.
#
# Dispatch to the SMP/RPS tuning script for the driver stack in this build:
#   - proprietary SDK (mt_wifi / l1dat) -> smp.sh
#   - open-source mac80211 or wired-only -> smp-mt76.sh

SMP_MT76="/sbin/smp-mt76.sh"
SMP="/sbin/smp.sh"

# Serialize netfilter flow-offload workqueues to match the single global
# mtk_flow_offload_mutex and prevent multi-core kworker spin contention
# under high concurrent flow counts (e.g. 20k+ flows on 32K PPE).
for wq in /sys/devices/virtual/workqueue/nf_ft_offload_add \
	  /sys/devices/virtual/workqueue/nf_ft_offload_del \
	  /sys/devices/virtual/workqueue/nf_ft_offload_stats; do
	[ -w "$wq/max_active" ] && echo 1 > "$wq/max_active"
done

if command -v l1dat >/dev/null 2>&1 || [ -n "$(find /lib/modules/"$(uname -r)" -name 'mt_wifi*.ko' 2>/dev/null)" ]; then
	[ -x "$SMP" ] && exec "$SMP" "$@"
else
	[ -x "$SMP_MT76" ] && exec "$SMP_MT76" "$@"
fi

exit 0
