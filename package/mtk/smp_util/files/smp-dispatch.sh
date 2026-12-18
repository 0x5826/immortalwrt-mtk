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

if command -v l1dat >/dev/null 2>&1 || [ -n "$(find /lib/modules/"$(uname -r)" -name 'mt_wifi*.ko' 2>/dev/null)" ]; then
	[ -x "$SMP" ] && exec "$SMP" "$@"
else
	[ -x "$SMP_MT76" ] && exec "$SMP_MT76" "$@"
fi

exit 0
