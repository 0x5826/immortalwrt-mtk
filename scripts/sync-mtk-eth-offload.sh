#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Idempotent sync script for porting MediaTek SoC Ethernet, PPE/Netfilter offload,
# WED wireless offload, and companion tuning/debug packages from mtk-openwrt-feeds
# (openwrt-25.12 / kernel 6.12) into immortalwrt-mtk.
#
# Usage:
#   ./scripts/sync-mtk-eth-offload.sh [path-to-mtk-openwrt-feeds]
#
# Default path: ../refs/mtk-openwrt-feeds (fallback: ../mtk-openwrt-feeds)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${1:-}" ]]; then
	FEEDS_DIR="$1"
elif [[ -d "${REPO_ROOT}/../refs/mtk-openwrt-feeds" ]]; then
	FEEDS_DIR="${REPO_ROOT}/../refs/mtk-openwrt-feeds"
else
	FEEDS_DIR="${REPO_ROOT}/../mtk-openwrt-feeds"
fi
if [[ ! -d "${FEEDS_DIR}" ]]; then
	echo "ERROR: Feeds directory not found: ${FEEDS_DIR}" >&2
	exit 1
fi
FEEDS_DIR="$(cd "${FEEDS_DIR}" && pwd)"

SRC_PATCH_DIR="${FEEDS_DIR}/25.12/files/target/linux/mediatek/patches-6.12"
DST_PATCH_DIR="${REPO_ROOT}/target/linux/mediatek/patches-6.12"

SRC_PPPQ="${FEEDS_DIR}/autobuild/unified/filogic/25.12/files/target/linux/mediatek/base-files/etc/init.d/pppq-ebl.init"
DST_PPPQ="${REPO_ROOT}/target/linux/mediatek/filogic/base-files/etc/init.d/pppq-ebl"

# smp_util, crypto-eip, and mtk-offload-presets are maintained locally in package/mtk/
# (adapted for ImmortalWrt firewall4, Filogic scoping, safexcel conflict, and one-click presets).
SRC_APPS=("netsys_dbg_util")
# Optional MT7988 TOPS/NPU flowblock offload kernel packages (pce + mtk_npu).
SRC_KERNEL_PKGS=("pce" "mtk_npu")
DST_PKG_DIR="${REPO_ROOT}/package/mtk"

MANIFEST_FILE="${REPO_ROOT}/scripts/mtk-eth-sync.manifest"

if [[ ! -d "${SRC_PATCH_DIR}" ]]; then
	echo "ERROR: Source patch directory not found: ${SRC_PATCH_DIR}" >&2
	exit 1
fi

# Exact allowlist matching MTK_ETH_OFFLOAD_PORTING_PLAN.md
# Layer 1: backports, net path types, PDMA IRQs DTS, optional TCP window check
# Layer 2: mtk_eth_soc, pcs, phylink USXGMII fix
# Layer 3: mtk_ppe / flow offload (excluding 999-ppe-28), tunnel paths
# Layer 4: mtk_wed
is_allowed_patch() {
	local name="$1"

	# Explicit exclusions (hard deps on unported DSA/board code or DIY conflicts)
	case "${name}" in
		999-ppe-28-mtk_ppe-add-mxl862-switch-dsa-tag-8021q-flow-offload-support.patch)
			return 1
			;;
		999-eth-99-*)
			# Local downstream eth fix patch, never overwrite or delete
			return 1
			;;
		999-ppe-98-*)
			# Local downstream virtual netdev stats patch, never overwrite or delete
			return 1
			;;
		999-ppe-99-*)
			# Local DIY dynamic PPE entries patch, never overwrite or delete
			return 1
			;;
		999-wed-99-*)
			# Local downstream WED fix patch, never overwrite or delete
			return 1
			;;
	esac

	case "${name}" in
		613-netfilter-optional-tcp-window-check.patch) return 0 ;;
		999-backport-*.patch) return 0 ;;
		999-crypto-01-add-eip197-inside-secure-support.patch) return 0 ;;
		# Exclude 999-crypto-03 (unbalanced local_bh_disable/enable on error goto acknowledge).
		999-crypto-04-extend-xfrm-packet-mode.patch) return 0 ;;
		999-crypto-05-add-xfrm-fragment-before-encrypt.patch) return 0 ;;
		999-crypto-07-xfrm-backport-kernel-7.1-fix-return-value-for-async-algo.patch) return 0 ;;
		999-net-01-*.patch|999-net-02-*.patch) return 0 ;;
		999-dts-07-arm64-dts-mediatek-add-mt7986-pdma-interrupts.patch) return 0 ;;
		999-dts-08-arm64-dts-mediatek-add-mt7981-pdma-interrupts.patch) return 0 ;;
		999-dts-mt7988a-rfb-05-arm64-dts-mediatek-move-phys-to-sgmiipcs-and-usxgmiisy.patch) return 0 ;;
		999-dts-mt7988a-rfb-09-arm64-dts-mediatek-add-PDMA-interrupts-for-RSS-and-HWLRO.patch) return 0 ;;
		# MT7988 TOPS/NPU power domain + PCE + NPU + EIP-197 Inline DTS (rfb-18 pairs atomically with 999-eth-36)
		999-pmdomain-01-mt7988-add-power-domain-driver.patch) return 0 ;;
		999-dts-mt7988a-rfb-18-arm64-dts-mediatek-fix-topmisc-base-addr.patch) return 0 ;;
		999-dts-mt7988a-rfb-19-arm64-dts-mediatek-add-pce-node.patch) return 0 ;;
		999-dts-mt7988a-rfb-20-arm64-dts-mediatek-add-npu-support.patch) return 0 ;;
		999-dts-mt7988a-rfb-22-arm64-dts-mt7988a-add-eip197-inline.patch) return 0 ;;
		999-eth-*.patch) return 0 ;;
		999-pcs-*.patch) return 0 ;;
		999-phy-02-*.patch) return 0 ;;
		999-ppe-*.patch) return 0 ;;
		# Explicit SFP allowlist: exclude 999-sfp-03 (dev_info log spam) and
		# 999-sfp-06 (global RTL8221B/RTL822x SGMII & soft_reset regression).
		999-sfp-01-*.patch|999-sfp-02-*.patch|999-sfp-04-*.patch|999-sfp-05-*.patch|999-sfp-07-*.patch) return 0 ;;
		999-tnl-*.patch) return 0 ;;
		# Keep only 999-wed-01..09 (WED v2/v3 fixes & debugfs compatible with upstream mt76 ABI).
		# Exclude 999-wed-10+ (MT7987 hwpath changes mtk_wed.h wpdma_tx scalar->array ABI,
		# which breaks upstream OpenWrt/ImmortalWrt package/kernel/mt76 compilation).
		999-wed-0[1-9]-*.patch) return 0 ;;
		*) return 1 ;;
	esac
}

# Read current Linux 6.12 sublevel (e.g. 121 from "LINUX_VERSION-6.12 = .121")
KERNEL_SUBLEVEL="$(awk -F'.' '/^LINUX_VERSION-6\.12/{gsub(/[^0-9]/,"",$NF); print $NF; exit}' "${REPO_ROOT}/target/linux/generic/kernel-6.12" 2>/dev/null || echo 0)"

# Apply minimal, deterministic tree-compatibility normalization into a temp file
# without mutating the upstream mtk-openwrt-feeds checkout.
prepare_src_patch() {
	local src_file="$1"
	local name="$2"
	local out_file="$3"

	cp "${src_file}" "${out_file}"

	case "${name}" in
		999-ppe-38-nft_flow_offload-add-ttl-learning-flow.patch)
			# Upstream c3fa477d4 rebased this hunk for Linux 6.12.122+ (NF_CT_EXT_TYPE_SIZE).
			# Adapt back to sizeof(...) automatically when the target tree is < 6.12.122.
			if [[ "${KERNEL_SUBLEVEL}" -gt 0 && "${KERNEL_SUBLEVEL}" -lt 122 ]] && grep -q 'NF_CT_EXT_TYPE_SIZE' "${out_file}"; then
				awk '
					/^@@ -72,6 \+74,7 @@ static __always_inline unsigned int tota/ {
						print "@@ -70,6 +72,7 @@ static __always_inline unsigned int tota"
						in_hunk = 1
						next
					}
					in_hunk && /^--- a\// { in_hunk = 0 }
					in_hunk { gsub(/NF_CT_EXT_TYPE_SIZE\(/, "sizeof(") }
					{ print }
				' "${out_file}" > "${out_file}.tmp"
				mv "${out_file}.tmp" "${out_file}"
				if grep -q 'NF_CT_EXT_TYPE_SIZE' "${out_file}"; then
					echo "ERROR: Failed to normalize ${name} for Linux 6.12.${KERNEL_SUBLEVEL}; upstream hunk layout changed." >&2
					exit 1
				fi
			fi
			;;
		999-ppe-45-mtk_ppe-add-source-mac-rewrite-for-3-address-station-egress.patch)
			# 999-ppe-28 (MXL862 DSA 8021q) is explicitly excluded, so <linux/dsa/8021q.h>
			# is absent from mtk_ppe_offload.c; adjust hunk #1 context accordingly.
			if grep -q '^ #include <linux/dsa/8021q.h>$' "${out_file}"; then
				awk '
					/^@@ -14,6 \+14,7 @@$/ {
						print "@@ -13,6 +13,7 @@"
						print " #include <net/netfilter/nf_conntrack_core.h>"
						in_hunk = 1
						next
					}
					in_hunk && /^@@ / { in_hunk = 0 }
					in_hunk && /^ #include <linux\/dsa\/8021q.h>$/ { next }
					{ print }
				' "${out_file}" > "${out_file}.tmp"
				mv "${out_file}.tmp" "${out_file}"
				if grep -q '^ #include <linux/dsa/8021q.h>$' "${out_file}" || ! grep -q '^ #include <net/netfilter/nf_conntrack_core.h>$' "${out_file}"; then
					echo "ERROR: Failed to normalize ${name} without 999-ppe-28; upstream hunk #1 layout changed." >&2
					exit 1
				fi
			fi
			;;
	esac
}

# Build list of previously synced patches from manifest (if present) for clean pruning
PREV_PATCHES_FILE="$(mktemp)"
NEW_PATCHES_FILE="$(mktemp)"
STAGE_PATCH_FILE="$(mktemp)"
trap 'rm -f "${PREV_PATCHES_FILE}" "${NEW_PATCHES_FILE}" "${STAGE_PATCH_FILE}" "${STAGE_PATCH_FILE}.tmp"' EXIT

if [[ -f "${MANIFEST_FILE}" ]]; then
	awk '/^patch /{print $2}' "${MANIFEST_FILE}" | sort -u > "${PREV_PATCHES_FILE}"
fi

mkdir -p "${DST_PATCH_DIR}"

added=0
updated=0
unchanged=0
removed=0

while IFS= read -r -d '' src_file; do
	name="$(basename "${src_file}")"
	if ! is_allowed_patch "${name}"; then
		continue
	fi
	echo "${name}" >> "${NEW_PATCHES_FILE}"
	dst_file="${DST_PATCH_DIR}/${name}"
	prepare_src_patch "${src_file}" "${name}" "${STAGE_PATCH_FILE}"
	if [[ ! -f "${dst_file}" ]]; then
		cp "${STAGE_PATCH_FILE}" "${dst_file}"
		chmod 0644 "${dst_file}"
		added=$((added + 1))
	elif ! cmp -s "${STAGE_PATCH_FILE}" "${dst_file}"; then
		cp "${STAGE_PATCH_FILE}" "${dst_file}"
		chmod 0644 "${dst_file}"
		updated=$((updated + 1))
	else
		unchanged=$((unchanged + 1))
	fi
done < <(find "${SRC_PATCH_DIR}" -maxdepth 1 -type f -name '*.patch' -print0 | sort -z)

sort -u -o "${NEW_PATCHES_FILE}" "${NEW_PATCHES_FILE}"

# Prune patches that were previously synced from MTK feeds but are no longer upstream/allowed
if [[ -s "${PREV_PATCHES_FILE}" ]]; then
	while IFS= read -r old_name; do
		if ! grep -Fxq "${old_name}" "${NEW_PATCHES_FILE}"; then
			if [[ -f "${DST_PATCH_DIR}/${old_name}" ]]; then
				rm -f "${DST_PATCH_DIR}/${old_name}"
				removed=$((removed + 1))
				echo "REMOVED stale patch: ${old_name}"
			fi
		fi
	done < "${PREV_PATCHES_FILE}"
fi

# Sync pppq-ebl init script
if [[ ! -f "${SRC_PPPQ}" ]]; then
	echo "ERROR: Source PPPQ init script not found: ${SRC_PPPQ}" >&2
	exit 1
fi
mkdir -p "$(dirname "${DST_PPPQ}")"
cp "${SRC_PPPQ}" "${DST_PPPQ}"
chmod 0755 "${DST_PPPQ}"

# Sync companion user-space utility packages (pure shell packages)
mkdir -p "${DST_PKG_DIR}"
for app in "${SRC_APPS[@]}"; do
	src_app="${FEEDS_DIR}/feed/app/${app}"
	dst_app="${DST_PKG_DIR}/${app}"
	if [[ ! -d "${src_app}" ]]; then
		echo "ERROR: Source package directory not found: ${src_app}" >&2
		exit 1
	fi
	rm -rf "${dst_app}"
	cp -R "${src_app}" "${dst_app}"
done

# Sync optional MT7988 TOPS/NPU kernel packages (flowblock-only; prune mtkhnat/dpdk .mk)
for kpkg in "${SRC_KERNEL_PKGS[@]}"; do
	src_kpkg="${FEEDS_DIR}/feed/kernel/${kpkg}"
	dst_kpkg="${DST_PKG_DIR}/${kpkg}"
	if [[ ! -d "${src_kpkg}" ]]; then
		echo "ERROR: Source kernel package directory not found: ${src_kpkg}" >&2
		exit 1
	fi
	rm -rf "${dst_kpkg}"
	cp -R "${src_kpkg}" "${dst_kpkg}"
	if [[ "${kpkg}" == "pce" ]]; then
		# Drop nonexistent mtkhnat conditional dependency and scope to MTK Filogic
		sed -i.bak 's|PACKAGE_kmod-mediatek_hnat:kmod-mediatek_hnat|@(TARGET_mediatek_filogic\|\|TARGET_mediatek_mt7988)|' "${dst_kpkg}/Makefile"
		rm -f "${dst_kpkg}/Makefile.bak"
	elif [[ "${kpkg}" == "mtk_npu" ]]; then
		rm -f "${dst_kpkg}/npu-nf_hnat.mk" "${dst_kpkg}/npu-mcast.mk" "${dst_kpkg}/npu-dpdk.mk"
		# Support building kmod-npu / kmod-npu-flow as both =y and =m (OpenWrt optional module)
		sed -i.bak 's/^ifeq (\$(CONFIG_PACKAGE_kmod-npu),y)$/ifneq (\$(CONFIG_PACKAGE_kmod-npu),)/' "${dst_kpkg}/npu.mk"
		sed -i.bak 's/^ifeq (\$(CONFIG_PACKAGE_kmod-npu-flow),y)$/ifneq (\$(CONFIG_PACKAGE_kmod-npu-flow),)/' "${dst_kpkg}/npu-flow.mk"
		# npu-flow.ko references xfrm_state_lookup_byaddr / __xfrm_state_destroy (requires kmod-ipsec / CONFIG_XFRM)
		awk '/\+@MTK_NPU_FLOW/{print "\t+kmod-ipsec \\"} {print}' "${dst_kpkg}/npu-flow.mk" > "${dst_kpkg}/npu-flow.mk.tmp"
		mv "${dst_kpkg}/npu-flow.mk.tmp" "${dst_kpkg}/npu-flow.mk"
		rm -f "${dst_kpkg}/npu.mk.bak" "${dst_kpkg}/npu-flow.mk.bak"
	fi
done

# Record manifest for idempotency & upstream tracking
feeds_commit="$(git -C "${FEEDS_DIR}" rev-parse HEAD 2>/dev/null || echo 'unknown')"
feeds_branch="$(git -C "${FEEDS_DIR}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo 'unknown')"
patch_count="$(wc -l < "${NEW_PATCHES_FILE}" | tr -d ' ')"

{
	echo "# Auto-generated by scripts/sync-mtk-eth-offload.sh"
	echo "feeds_branch=${feeds_branch}"
	echo "feeds_commit=${feeds_commit}"
	echo "patch_count=${patch_count}"
	echo "pppq_init=target/linux/mediatek/filogic/base-files/etc/init.d/pppq-ebl"
	for app in "${SRC_APPS[@]}"; do
		echo "package=package/mtk/${app}"
	done
	for kpkg in "${SRC_KERNEL_PKGS[@]}"; do
		echo "package=package/mtk/${kpkg}"
	done
	while IFS= read -r pname; do
		echo "patch ${pname}"
	done < "${NEW_PATCHES_FILE}"
} > "${MANIFEST_FILE}"

echo "=== MTK ETH/Offload Sync Complete ==="
echo "Source commit : ${feeds_commit} (${feeds_branch})"
echo "Patches total : ${patch_count} (added=${added}, updated=${updated}, unchanged=${unchanged}, removed=${removed})"
echo "Manifest      : ${MANIFEST_FILE}"
