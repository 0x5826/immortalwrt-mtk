// SPDX-License-Identifier: GPL-2.0-only
/*
 * mtk-csi-daemon: Lightweight MediaTek mt7915/mt798x Wi-Fi CSI sensing daemon
 *
 * Uses Top-50% sensitive subcarrier temporal std + frame-to-frame Pearson
 * decorrelation (1 - corr) + EMA smoothing + 80th-percentile baseline
 * calibration + instant trigger with hold-time hysteresis.
 */

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <net/if.h>
#include <netinet/ip_icmp.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <linux/nl80211.h>
#include <netlink/attr.h>
#include <netlink/genl/ctrl.h>
#include <netlink/genl/genl.h>
#include <netlink/msg.h>
#include <netlink/netlink.h>

#define MTK_NL80211_VENDOR_ID          0x0ce7
#define MTK_NL80211_VENDOR_SUBCMD_CSI  0xc2

#define STATE_FILE_PATH      "/tmp/mtk_csi_state.json"
#define STATE_FILE_TMP       "/tmp/mtk_csi_state.json.tmp"
#define BASELINE_FILE_PATH   "/etc/mtk_csi_baseline.json"

#define SSE_PORT             18091
#define SSE_MAX_CLIENTS      4

#define MAX_SUBCARRIERS      512
#define MAX_CHAINS           8
#define WIN_FRAMES           25
#define WIN_MAX_AGE_MS       1500ULL
#define HOLD_MS              2500ULL
#define HISTORY_LEN          120
#define EVENTS_LEN           20
#define CAL_DURATION_SEC     6
#define MAX_CAL_SAMPLES      512

enum mtk_vendor_attr_csi_ctrl {
	MTK_VENDOR_ATTR_CSI_CTRL_UNSPEC,
	MTK_VENDOR_ATTR_CSI_CTRL_CFG,
	MTK_VENDOR_ATTR_CSI_CTRL_CFG_MODE,
	MTK_VENDOR_ATTR_CSI_CTRL_CFG_TYPE,
	MTK_VENDOR_ATTR_CSI_CTRL_CFG_VAL1,
	MTK_VENDOR_ATTR_CSI_CTRL_CFG_VAL2,
	MTK_VENDOR_ATTR_CSI_CTRL_MAC_ADDR,
	MTK_VENDOR_ATTR_CSI_CTRL_INTERVAL,
	MTK_VENDOR_ATTR_CSI_CTRL_STA_INTERVAL,
	MTK_VENDOR_ATTR_CSI_CTRL_DUMP_NUM,
	MTK_VENDOR_ATTR_CSI_CTRL_DATA,
	MTK_VENDOR_ATTR_CSI_CTRL_DUMP_MAC_FILTER,
	NUM_MTK_VENDOR_ATTRS_CSI_CTRL,
	MTK_VENDOR_ATTR_CSI_CTRL_MAX = NUM_MTK_VENDOR_ATTRS_CSI_CTRL - 1
};

enum mtk_vendor_attr_csi_data {
	MTK_VENDOR_ATTR_CSI_DATA_UNSPEC,
	MTK_VENDOR_ATTR_CSI_DATA_PAD,
	MTK_VENDOR_ATTR_CSI_DATA_VER,
	MTK_VENDOR_ATTR_CSI_DATA_TS,
	MTK_VENDOR_ATTR_CSI_DATA_RSSI,
	MTK_VENDOR_ATTR_CSI_DATA_SNR,
	MTK_VENDOR_ATTR_CSI_DATA_BW,
	MTK_VENDOR_ATTR_CSI_DATA_CH_IDX,
	MTK_VENDOR_ATTR_CSI_DATA_TA,
	MTK_VENDOR_ATTR_CSI_DATA_NUM,
	MTK_VENDOR_ATTR_CSI_DATA_I,
	MTK_VENDOR_ATTR_CSI_DATA_Q,
	MTK_VENDOR_ATTR_CSI_DATA_INFO,
	MTK_VENDOR_ATTR_CSI_DATA_RSVD1,
	MTK_VENDOR_ATTR_CSI_DATA_RSVD2,
	MTK_VENDOR_ATTR_CSI_DATA_RSVD3,
	MTK_VENDOR_ATTR_CSI_DATA_RSVD4,
	MTK_VENDOR_ATTR_CSI_DATA_TX_ANT,
	MTK_VENDOR_ATTR_CSI_DATA_RX_ANT,
	MTK_VENDOR_ATTR_CSI_DATA_MODE,
	MTK_VENDOR_ATTR_CSI_DATA_CHAIN_INFO,
	NUM_MTK_VENDOR_ATTRS_CSI_DATA,
	MTK_VENDOR_ATTR_CSI_DATA_MAX = NUM_MTK_VENDOR_ATTRS_CSI_DATA - 1
};

enum motion_state {
	STATE_STILL = 0,
	STATE_PRESENCE = 1,
	STATE_WALKING = 2,
	STATE_SURGE = 3
};

struct chain_window {
	float norm_amp[WIN_FRAMES][MAX_SUBCARRIERS];
	uint64_t frame_ms[WIN_FRAMES];
	float prev_norm[MAX_SUBCARRIERS];
	bool has_prev;
	float last_corr_diff;
	float last_i[MAX_SUBCARRIERS];
	float last_q[MAX_SUBCARRIERS];
	uint32_t last_csi_ts;
	uint64_t last_seen_ms;
	int head;
	int count;
	int subcarriers;
	int bw_code;
};

struct phase_sample {
	float angle;
	uint64_t ts_ms;
};

struct hist_point {
	time_t ts;
	float score;
	float activity;
	int state;
};

struct state_event {
	time_t ts;
	int from_state;
	int to_state;
	float activity;
};

struct daemon_ctx {
	char iface[32];
	int ifidx;
	bool has_mac;
	uint8_t target_mac[6];
	char target_mac_str[20];
	char target_ip[48];
	bool probe_enabled;
	int sample_hz;
	float sens_scale; /* low=1.4, medium=1.0, high=0.65 */
	char sens_name[16];
	char webhook_url[256];
	int webhook_cooldown;
	time_t last_webhook_ts;

	struct nl_sock *nl;
	int nl80211_id;
	int icmp_fd;
	uint16_t probe_seq;

	/* Embedded non-blocking SSE server */
	int sse_listen_fd;
	int sse_clients[SSE_MAX_CLIENTS];

	struct chain_window chains[MAX_CHAINS];
	struct phase_sample phase_diff_hist[MAX_CHAINS][WIN_FRAMES];
	int phase_head[MAX_CHAINS];
	int phase_count[MAX_CHAINS];

	int active_bw_code;
	int active_bw_mhz;
	int active_subcarriers;
	int active_rx_mode;
	uint64_t last_mode_match_ms;
	bool rssi_ema_init;
	float rssi_ema;
	int rssi_outlier_streak;
	int last_rssi;
	int last_snr;
	uint64_t total_frames;
	uint64_t frames_this_sec;
	float sample_rate_hz;

	/* Baseline & 80th-percentile calibration */
	bool calibrated;
	bool calibrating;
	uint64_t cal_start_ms;
	float cal_samples[MAX_CAL_SAMPLES];
	int cal_n;
	float baseline;
	float motion_th;
	float active_th;
	float surge_th;
	float override_motion_th;
	float override_active_th;
	float override_surge_th;

	/* Instant-trigger classification with hold hysteresis */
	int state;
	uint64_t last_trigger_ms;
	bool ema_init;
	float ema_score;
	float activity;
	float top_std_score;
	float corr_score;
	float phase_score;

	struct hist_point history[HISTORY_LEN];
	int hist_head;
	int hist_count;

	struct state_event events[EVENTS_LEN];
	int event_head;
	int event_count;
};

static volatile sig_atomic_t g_stop = 0;
static volatile sig_atomic_t g_calibrate_req = 0;

static void handle_signal(int sig)
{
	if (sig == SIGUSR1)
		g_calibrate_req = 1;
	else
		g_stop = 1;
}

static uint64_t now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static int cmp_float(const void *a, const void *b)
{
	float fa = *(const float *)a;
	float fb = *(const float *)b;
	return (fa > fb) - (fa < fb);
}

static int parse_mac(const char *str, uint8_t mac[6])
{
	unsigned int v[6];
	char extra;
	if (sscanf(str, "%2x:%2x:%2x:%2x:%2x:%2x%c",
		   &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &extra) != 6)
		return -1;
	for (int i = 0; i < 6; i++)
		mac[i] = (uint8_t)v[i];
	return 0;
}

static bool resolve_ip_from_mac(const char *mac_str, char *ip_out, size_t ip_sz)
{
	FILE *fp;
	char line[256];

	if (!mac_str || !*mac_str)
		return false;

	fp = fopen("/proc/net/arp", "r");
	if (fp) {
		while (fgets(line, sizeof(line), fp)) {
			char ip[48], hw[16], fl[16], mac[32];
			if (sscanf(line, "%47s %15s %15s %31s", ip, hw, fl, mac) == 4 &&
			    strcasecmp(mac, mac_str) == 0) {
				snprintf(ip_out, ip_sz, "%s", ip);
				fclose(fp);
				return true;
			}
		}
		fclose(fp);
	}

	fp = fopen("/tmp/dhcp.leases", "r");
	if (fp) {
		while (fgets(line, sizeof(line), fp)) {
			char ts[32], mac[32], ip[48];
			if (sscanf(line, "%31s %31s %47s", ts, mac, ip) == 3 &&
			    strcasecmp(mac, mac_str) == 0) {
				snprintf(ip_out, ip_sz, "%s", ip);
				fclose(fp);
				return true;
			}
		}
		fclose(fp);
	}
	return false;
}

static bool is_valid_webhook_url(const char *url)
{
	if (!url || !*url)
		return false;
	if (strncmp(url, "http://", 7) != 0 && strncmp(url, "https://", 8) != 0)
		return false;
	for (const char *p = url; *p; p++) {
		unsigned char c = (unsigned char)*p;
		if (c <= 0x20 || c >= 0x7f || c == '\'' || c == '"' ||
		    c == '`' || c == '$' || c == ';' || c == '|' || c == '&' || c == '\\')
			return false;
	}
	return true;
}

static uint16_t icmp_checksum(const void *buf, size_t len)
{
	const uint16_t *p = buf;
	uint32_t sum = 0;
	while (len > 1) {
		sum += *p++;
		len -= 2;
	}
	if (len == 1)
		sum += *(const uint8_t *)p;
	sum = (sum >> 16) + (sum & 0xffff);
	sum += (sum >> 16);
	return (uint16_t)(~sum);
}

static void send_icmp_probe(struct daemon_ctx *ctx)
{
	struct sockaddr_in dst;
	struct icmphdr hdr;

	if (ctx->icmp_fd < 0 || !ctx->target_ip[0])
		return;

	memset(&dst, 0, sizeof(dst));
	dst.sin_family = AF_INET;
	if (inet_pton(AF_INET, ctx->target_ip, &dst.sin_addr) != 1)
		return;

	memset(&hdr, 0, sizeof(hdr));
	hdr.type = ICMP_ECHO;
	hdr.code = 0;
	hdr.un.echo.id = htons((uint16_t)(getpid() & 0xffff));
	hdr.un.echo.sequence = htons(++ctx->probe_seq);
	hdr.checksum = icmp_checksum(&hdr, sizeof(hdr));

	(void)sendto(ctx->icmp_fd, &hdr, sizeof(hdr), MSG_DONTWAIT,
		     (struct sockaddr *)&dst, sizeof(dst));
}

static int nl_finish_cb(struct nl_msg *msg, void *arg)
{
	int *done = arg;
	(void)msg;
	*done = 1;
	return NL_SKIP;
}

static int nl_ack_cb(struct nl_msg *msg, void *arg)
{
	int *done = arg;
	(void)msg;
	*done = 1;
	return NL_STOP;
}

static int nl_err_cb(struct sockaddr_nl *nla, struct nlmsgerr *err, void *arg)
{
	int *ret = arg;
	(void)nla;
	*ret = err->error;
	return NL_STOP;
}

static int send_csi_ctrl(struct daemon_ctx *ctx, uint8_t mode, uint8_t type,
			 uint8_t v1, uint8_t v2, const uint8_t *mac,
			 uint32_t interval_us, bool set_interval)
{
	struct nl_msg *msg = nlmsg_alloc();
	struct nl_cb *cb = nl_cb_alloc(NL_CB_DEFAULT);
	struct nlattr *vdata, *cfg, *mac_attr;
	int err = 0, done = 0;

	if (!msg || !cb) {
		nlmsg_free(msg);
		nl_cb_put(cb);
		return -ENOMEM;
	}

	genlmsg_put(msg, 0, 0, ctx->nl80211_id, 0, 0, NL80211_CMD_VENDOR, 0);
	nla_put_u32(msg, NL80211_ATTR_IFINDEX, ctx->ifidx);
	nla_put_u32(msg, NL80211_ATTR_VENDOR_ID, MTK_NL80211_VENDOR_ID);
	nla_put_u32(msg, NL80211_ATTR_VENDOR_SUBCMD, MTK_NL80211_VENDOR_SUBCMD_CSI);

	vdata = nla_nest_start(msg, NL80211_ATTR_VENDOR_DATA);
	if (set_interval) {
		nla_put_u32(msg, MTK_VENDOR_ATTR_CSI_CTRL_INTERVAL, interval_us);
	} else {
		cfg = nla_nest_start(msg, MTK_VENDOR_ATTR_CSI_CTRL_CFG);
		nla_put_u8(msg, MTK_VENDOR_ATTR_CSI_CTRL_CFG_MODE, mode);
		nla_put_u8(msg, MTK_VENDOR_ATTR_CSI_CTRL_CFG_TYPE, type);
		nla_put_u8(msg, MTK_VENDOR_ATTR_CSI_CTRL_CFG_VAL1, v1);
		nla_put_u8(msg, MTK_VENDOR_ATTR_CSI_CTRL_CFG_VAL2, v2);
		nla_nest_end(msg, cfg);

		if (mac) {
			mac_attr = nla_nest_start(msg, MTK_VENDOR_ATTR_CSI_CTRL_MAC_ADDR);
			for (int i = 0; i < 6; i++)
				nla_put_u8(msg, i, mac[i]);
			nla_nest_end(msg, mac_attr);
		}
	}
	nla_nest_end(msg, vdata);

	nl_cb_err(cb, NL_CB_CUSTOM, nl_err_cb, &err);
	nl_cb_set(cb, NL_CB_ACK, NL_CB_CUSTOM, nl_ack_cb, &done);
	nl_cb_set(cb, NL_CB_FINISH, NL_CB_CUSTOM, nl_finish_cb, &done);

	if (nl_send_auto_complete(ctx->nl, msg) < 0) {
		nlmsg_free(msg);
		nl_cb_put(cb);
		return -EIO;
	}

	while (!done && err == 0 && !g_stop) {
		int r = nl_recvmsgs(ctx->nl, cb);
		if (r < 0) {
			err = r;
			break;
		}
	}

	nlmsg_free(msg);
	nl_cb_put(cb);
	return err;
}

static int csi_arm(struct daemon_ctx *ctx)
{
	uint32_t interval_us = (ctx->sample_hz > 0) ? (1000000U / (uint32_t)ctx->sample_hz) : 50000U;
	if (interval_us < 10000U)
		interval_us = 10000U;

	send_csi_ctrl(ctx, 0, 0, 0, 0, NULL, 0, false);
	send_csi_ctrl(ctx, 0, 0, 0, 0, NULL, interval_us, true);
	send_csi_ctrl(ctx, 2, 3, 0, 34, NULL, 0, false);
	send_csi_ctrl(ctx, 2, 9, 1, 0, NULL, 0, false);
	send_csi_ctrl(ctx, 2, 5, 1, 0, NULL, 0, false);
	if (ctx->has_mac)
		send_csi_ctrl(ctx, 2, 8, 1, 1, ctx->target_mac, 0, false);
	return send_csi_ctrl(ctx, 1, 0, 0, 0, NULL, 0, false);
}

static void csi_disarm(struct daemon_ctx *ctx)
{
	if (ctx->nl && ctx->ifidx > 0)
		send_csi_ctrl(ctx, 0, 0, 0, 0, NULL, 0, false);
}

static void reset_windows(struct daemon_ctx *ctx)
{
	memset(ctx->chains, 0, sizeof(ctx->chains));
	memset(ctx->phase_head, 0, sizeof(ctx->phase_head));
	memset(ctx->phase_count, 0, sizeof(ctx->phase_count));
	ctx->ema_init = false;
}

static void process_csi_frame(struct daemon_ctx *ctx, int tx_ant, int rx_ant,
			      int bw_code, int rx_mode, uint32_t csi_ts,
			      int rssi, int snr, int data_num,
			      const int16_t *di, const int16_t *dq)
{
	int bw_mhz = 20;
	if (bw_code == 1) bw_mhz = 40;
	else if (bw_code == 2) bw_mhz = 80;
	else if (bw_code >= 3) bw_mhz = 160;

	if (data_num <= 0 || data_num > MAX_SUBCARRIERS)
		return;
	if (tx_ant < 0) tx_ant = 0;
	if (rx_ant < 0) rx_ant = 0;

	int stream_idx = (tx_ant & 1) * 4 + (rx_ant & 3);
	if (stream_idx < 0 || stream_idx >= MAX_CHAINS)
		return;

	uint64_t tnow = now_ms();

	/* Lock onto wider bandwidth; discard narrow 20MHz fallback frames */
	if (ctx->active_bw_code > 0 && bw_code < ctx->active_bw_code)
		return;
	if (bw_code > ctx->active_bw_code ||
	    (ctx->active_subcarriers != 0 && ctx->active_subcarriers != data_num)) {
		reset_windows(ctx);
		ctx->active_bw_code = bw_code;
		ctx->active_rx_mode = rx_mode;
		ctx->last_mode_match_ms = tnow;
		ctx->rssi_ema_init = false;
		ctx->rssi_outlier_streak = 0;
	}

	/* Lock onto dominant PHY mode (HE/VHT/HT) to prevent bimodal window spikes */
	if (rx_mode >= 0) {
		if (ctx->active_rx_mode < 0) {
			ctx->active_rx_mode = rx_mode;
			ctx->last_mode_match_ms = tnow;
		} else if (rx_mode != ctx->active_rx_mode) {
			if (tnow - ctx->last_mode_match_ms < 2000ULL)
				return;
			reset_windows(ctx);
			ctx->active_rx_mode = rx_mode;
			ctx->last_mode_match_ms = tnow;
		} else {
			ctx->last_mode_match_ms = tnow;
		}
	}

	/* Reject isolated >10 dB RSSI step jumps (e.g., control/ACK/power-switch frames) */
	if (rssi != 0) {
		if (!ctx->rssi_ema_init) {
			ctx->rssi_ema = (float)rssi;
			ctx->rssi_ema_init = true;
			ctx->rssi_outlier_streak = 0;
		} else if (fabsf((float)rssi - ctx->rssi_ema) > 10.0f) {
			ctx->rssi_outlier_streak++;
			if (ctx->rssi_outlier_streak < 6)
				return;
			reset_windows(ctx);
			ctx->rssi_ema = (float)rssi;
			ctx->rssi_outlier_streak = 0;
		} else {
			ctx->rssi_outlier_streak = 0;
			ctx->rssi_ema = 0.05f * (float)rssi + 0.95f * ctx->rssi_ema;
		}
	}

	ctx->active_bw_mhz = bw_mhz;
	ctx->active_subcarriers = data_num;
	ctx->last_rssi = rssi;
	ctx->last_snr = snr;
	ctx->total_frames++;
	ctx->frames_this_sec++;

	/* Mean amplitude normalization across valid subcarriers (cancels Wi-Fi AGC jumps) */
	float raw_amp[MAX_SUBCARRIERS];
	double amp_sum = 0.0;
	int valid_cnt = 0;

	for (int k = 0; k < data_num; k++) {
		if (di[k] == 0 && dq[k] == 0) {
			raw_amp[k] = 0.0f;
			continue;
		}
		float fi = (float)di[k];
		float fq = (float)dq[k];
		float a = sqrtf(fi * fi + fq * fq);
		raw_amp[k] = a;
		amp_sum += (double)a;
		valid_cnt++;
	}

	if (valid_cnt < 16 || amp_sum < 1.0)
		return;

	float mean_amp = (float)(amp_sum / (double)valid_cnt);
	struct chain_window *cw = &ctx->chains[stream_idx];
	int slot = cw->head;

	for (int k = 0; k < data_num; k++) {
		cw->norm_amp[slot][k] = raw_amp[k] / mean_amp;
		cw->last_i[k] = (float)di[k] / mean_amp;
		cw->last_q[k] = (float)dq[k] / mean_amp;
	}

	/* Frame-to-frame Pearson decorrelation (instant 1-frame sensitivity) */
	float corr_diff = 0.0f;
	if (cw->has_prev && cw->subcarriers == data_num) {
		double m1 = 0.0, m2 = 0.0;
		int n = 0;
		for (int k = 0; k < data_num; k++) {
			float a = cw->norm_amp[slot][k];
			float b = cw->prev_norm[k];
			if (a > 0.0f && b > 0.0f) {
				m1 += (double)a;
				m2 += (double)b;
				n++;
			}
		}
		if (n >= 16) {
			m1 /= (double)n;
			m2 /= (double)n;
			double cov = 0.0, v1 = 0.0, v2 = 0.0;
			for (int k = 0; k < data_num; k++) {
				float a = cw->norm_amp[slot][k];
				float b = cw->prev_norm[k];
				if (a > 0.0f && b > 0.0f) {
					double d1 = (double)a - m1;
					double d2 = (double)b - m2;
					cov += d1 * d2;
					v1 += d1 * d1;
					v2 += d2 * d2;
				}
			}
			double denom = sqrt(v1 * v2);
			if (denom > 1e-6) {
				double corr = cov / denom;
				if (corr > 1.0) corr = 1.0;
				if (corr < -1.0) corr = -1.0;
				corr_diff = (float)fmax(0.0, 1.0 - corr);
			}
		}
	}
	memcpy(cw->prev_norm, cw->norm_amp[slot], (size_t)data_num * sizeof(float));
	cw->has_prev = true;
	cw->last_corr_diff = corr_diff;

	cw->frame_ms[slot] = tnow;
	cw->head = (cw->head + 1) % WIN_FRAMES;
	if (cw->count < WIN_FRAMES)
		cw->count++;
	cw->subcarriers = data_num;
	cw->bw_code = bw_code;
	cw->last_csi_ts = csi_ts;
	cw->last_seen_ms = tnow;

	/* Strict same-packet multi-antenna conjugate phase difference */
	int ref_idx = (tx_ant & 1) * 4;
	if ((rx_ant & 3) > 0 && ctx->chains[ref_idx].count > 0 &&
	    ctx->chains[ref_idx].subcarriers == data_num &&
	    ctx->chains[ref_idx].last_csi_ts == csi_ts &&
	    csi_ts != 0) {
		double re_sum = 0.0, im_sum = 0.0;
		for (int k = 0; k < data_num; k++) {
			float i0 = ctx->chains[ref_idx].last_i[k];
			float q0 = ctx->chains[ref_idx].last_q[k];
			float i1 = cw->last_i[k];
			float q1 = cw->last_q[k];
			if ((i0 == 0.0f && q0 == 0.0f) || (i1 == 0.0f && q1 == 0.0f))
				continue;
			re_sum += (double)(i1 * i0 + q1 * q0);
			im_sum += (double)(q1 * i0 - i1 * q0);
		}
		float angle = (float)atan2(im_sum, re_sum);
		int ph = ctx->phase_head[stream_idx];
		ctx->phase_diff_hist[stream_idx][ph].angle = angle;
		ctx->phase_diff_hist[stream_idx][ph].ts_ms = tnow;
		ctx->phase_head[stream_idx] = (ph + 1) % WIN_FRAMES;
		if (ctx->phase_count[stream_idx] < WIN_FRAMES)
			ctx->phase_count[stream_idx]++;
	}
}

static int nl_dump_csi_cb(struct nl_msg *msg, void *arg)
{
	struct daemon_ctx *ctx = arg;
	struct nlattr *attrs[NL80211_ATTR_MAX + 1];
	struct nlattr *tb[NUM_MTK_VENDOR_ATTRS_CSI_CTRL];
	struct nlattr *tb_data[NUM_MTK_VENDOR_ATTRS_CSI_DATA];
	struct genlmsghdr *gnlh = nlmsg_data(nlmsg_hdr(msg));

	nla_parse(attrs, NL80211_ATTR_MAX, genlmsg_attrdata(gnlh, 0),
		  genlmsg_attrlen(gnlh, 0), NULL);
	if (!attrs[NL80211_ATTR_VENDOR_DATA])
		return NL_SKIP;

	nla_parse_nested(tb, MTK_VENDOR_ATTR_CSI_CTRL_MAX,
			 attrs[NL80211_ATTR_VENDOR_DATA], NULL);
	if (!tb[MTK_VENDOR_ATTR_CSI_CTRL_DATA])
		return NL_SKIP;

	nla_parse_nested(tb_data, MTK_VENDOR_ATTR_CSI_DATA_MAX,
			 tb[MTK_VENDOR_ATTR_CSI_CTRL_DATA], NULL);

	if (!tb_data[MTK_VENDOR_ATTR_CSI_DATA_NUM] ||
	    !tb_data[MTK_VENDOR_ATTR_CSI_DATA_I] ||
	    !tb_data[MTK_VENDOR_ATTR_CSI_DATA_Q])
		return NL_SKIP;

	int data_num = (int)nla_get_u32(tb_data[MTK_VENDOR_ATTR_CSI_DATA_NUM]);
	if (data_num <= 0 || data_num > MAX_SUBCARRIERS)
		return NL_SKIP;

	int8_t rssi = tb_data[MTK_VENDOR_ATTR_CSI_DATA_RSSI] ?
		      (int8_t)nla_get_u8(tb_data[MTK_VENDOR_ATTR_CSI_DATA_RSSI]) : 0;
	uint8_t snr = tb_data[MTK_VENDOR_ATTR_CSI_DATA_SNR] ?
		      nla_get_u8(tb_data[MTK_VENDOR_ATTR_CSI_DATA_SNR]) : 0;
	uint8_t bw = tb_data[MTK_VENDOR_ATTR_CSI_DATA_BW] ?
		     nla_get_u8(tb_data[MTK_VENDOR_ATTR_CSI_DATA_BW]) : 0;
	int rx_mode = tb_data[MTK_VENDOR_ATTR_CSI_DATA_MODE] ?
		      (int)nla_get_u8(tb_data[MTK_VENDOR_ATTR_CSI_DATA_MODE]) : -1;
	uint16_t tx_ant = tb_data[MTK_VENDOR_ATTR_CSI_DATA_TX_ANT] ?
			  nla_get_u16(tb_data[MTK_VENDOR_ATTR_CSI_DATA_TX_ANT]) : 0;
	uint16_t rx_ant = tb_data[MTK_VENDOR_ATTR_CSI_DATA_RX_ANT] ?
			  nla_get_u16(tb_data[MTK_VENDOR_ATTR_CSI_DATA_RX_ANT]) : 0;
	uint32_t csi_ts = tb_data[MTK_VENDOR_ATTR_CSI_DATA_TS] ?
			  nla_get_u32(tb_data[MTK_VENDOR_ATTR_CSI_DATA_TS]) : 0;

	int16_t di[MAX_SUBCARRIERS] = {0};
	int16_t dq[MAX_SUBCARRIERS] = {0};
	struct nlattr *cur;
	int rem, idx = 0;

	nla_for_each_nested(cur, tb_data[MTK_VENDOR_ATTR_CSI_DATA_I], rem) {
		if (idx >= data_num) break;
		di[idx++] = (int16_t)nla_get_u16(cur);
	}
	idx = 0;
	nla_for_each_nested(cur, tb_data[MTK_VENDOR_ATTR_CSI_DATA_Q], rem) {
		if (idx >= data_num) break;
		dq[idx++] = (int16_t)nla_get_u16(cur);
	}

	process_csi_frame(ctx, tx_ant, rx_ant, bw, rx_mode, csi_ts, (int)rssi, (int)snr, data_num, di, dq);
	return NL_OK;
}

static void poll_csi_dump(struct daemon_ctx *ctx, uint16_t max_pkts)
{
	struct nl_msg *msg = nlmsg_alloc();
	struct nl_cb *cb = nl_cb_alloc(NL_CB_DEFAULT);
	struct nlattr *vdata;
	int done = 0, err = 0;

	if (!msg || !cb) {
		nlmsg_free(msg);
		nl_cb_put(cb);
		return;
	}

	genlmsg_put(msg, 0, 0, ctx->nl80211_id, 0, NLM_F_DUMP, NL80211_CMD_VENDOR, 0);
	nla_put_u32(msg, NL80211_ATTR_IFINDEX, ctx->ifidx);
	nla_put_u32(msg, NL80211_ATTR_VENDOR_ID, MTK_NL80211_VENDOR_ID);
	nla_put_u32(msg, NL80211_ATTR_VENDOR_SUBCMD, MTK_NL80211_VENDOR_SUBCMD_CSI);

	vdata = nla_nest_start(msg, NL80211_ATTR_VENDOR_DATA);
	nla_put_u16(msg, MTK_VENDOR_ATTR_CSI_CTRL_DUMP_NUM, max_pkts);
	nla_nest_end(msg, vdata);

	nl_cb_set(cb, NL_CB_VALID, NL_CB_CUSTOM, nl_dump_csi_cb, ctx);
	nl_cb_set(cb, NL_CB_FINISH, NL_CB_CUSTOM, nl_finish_cb, &done);
	nl_cb_err(cb, NL_CB_CUSTOM, nl_err_cb, &err);

	if (nl_send_auto_complete(ctx->nl, msg) >= 0) {
		while (!done && err == 0 && !g_stop) {
			if (nl_recvmsgs(ctx->nl, cb) < 0)
				break;
		}
	}

	nlmsg_free(msg);
	nl_cb_put(cb);
}

static int count_active_chains(const struct daemon_ctx *ctx, uint64_t tnow)
{
	int rx_mask = 0;
	for (int c = 0; c < MAX_CHAINS; c++) {
		if (ctx->chains[c].count >= 3 && (tnow - ctx->chains[c].last_seen_ms) < WIN_MAX_AGE_MS)
			rx_mask |= (1 << (c & 3));
	}
	int cnt = 0;
	for (int b = 0; b < 4; b++) {
		if (rx_mask & (1 << b)) cnt++;
	}
	return cnt;
}

static void compute_features(struct daemon_ctx *ctx, uint64_t tnow)
{
	double top_std_sum = 0.0;
	double corr_sum = 0.0;
	int active_streams = 0;
	float sc_stds[MAX_SUBCARRIERS];

	for (int c = 0; c < MAX_CHAINS; c++) {
		struct chain_window *cw = &ctx->chains[c];
		if (cw->count < 3 || (tnow - cw->last_seen_ms) > WIN_MAX_AGE_MS)
			continue;

		int valid_sc = 0;
		for (int k = 0; k < cw->subcarriers; k++) {
			double mean = 0.0;
			int nz = 0;
			for (int f = 0; f < cw->count; f++) {
				if (tnow - cw->frame_ms[f] > WIN_MAX_AGE_MS)
					continue;
				float v = cw->norm_amp[f][k];
				if (v > 0.0f) {
					mean += (double)v;
					nz++;
				}
			}
			if (nz < 3)
				continue;
			mean /= (double)nz;
			double var = 0.0;
			for (int f = 0; f < cw->count; f++) {
				if (tnow - cw->frame_ms[f] > WIN_MAX_AGE_MS)
					continue;
				float v = cw->norm_amp[f][k];
				if (v > 0.0f) {
					double d = (double)v - mean;
					var += d * d;
				}
			}
			sc_stds[valid_sc++] = (float)sqrt(var / (double)nz);
		}

		if (valid_sc >= 8) {
			/* Take Top-50% most responsive subcarriers (matches ESP32-C6 sensitivity) */
			qsort(sc_stds, (size_t)valid_sc, sizeof(float), cmp_float);
			int k_top = valid_sc / 2;
			if (k_top < 4) k_top = 4;
			double ssum = 0.0;
			for (int i = valid_sc - k_top; i < valid_sc; i++)
				ssum += (double)sc_stds[i];
			top_std_sum += ssum / (double)k_top;
			corr_sum += (double)cw->last_corr_diff;
			active_streams++;
		}
	}

	float top_std = (active_streams > 0) ? (float)(top_std_sum / (double)active_streams) : 0.0f;
	float corr_diff = (active_streams > 0) ? (float)(corr_sum / (double)active_streams) : 0.0f;

	/* Per-antenna-pair same-packet phase dispersion */
	double ph_sum = 0.0;
	int ph_pairs = 0;
	for (int c = 0; c < MAX_CHAINS; c++) {
		if (ctx->phase_count[c] < 4)
			continue;
		int valid_ph = 0;
		double cs = 0.0, sn = 0.0;
		for (int i = 0; i < ctx->phase_count[c]; i++) {
			if (tnow - ctx->phase_diff_hist[c][i].ts_ms > WIN_MAX_AGE_MS)
				continue;
			cs += cos((double)ctx->phase_diff_hist[c][i].angle);
			sn += sin((double)ctx->phase_diff_hist[c][i].angle);
			valid_ph++;
		}
		if (valid_ph >= 4) {
			double R = sqrt(cs * cs + sn * sn) / (double)valid_ph;
			if (R > 1.0) R = 1.0;
			if (R < 0.0) R = 0.0;
			ph_sum += sqrt(fmax(0.0, 1.0 - R));
			ph_pairs++;
		}
	}
	float phase_disp = (ph_pairs > 0) ? (float)(ph_sum / (double)ph_pairs) : 0.0f;

	ctx->top_std_score = top_std * 160.0f;
	ctx->corr_score = corr_diff * 80.0f;
	ctx->phase_score = phase_disp * 20.0f;

	float raw_score = ctx->top_std_score + ctx->corr_score;
	if (active_streams == 0) {
		ctx->ema_score = 0.0f;
		ctx->ema_init = false;
	} else if (!ctx->ema_init) {
		ctx->ema_score = raw_score;
		ctx->ema_init = true;
	} else {
		ctx->ema_score = 0.45f * raw_score + 0.55f * ctx->ema_score;
	}
}

static void save_baseline(const struct daemon_ctx *ctx)
{
	FILE *fp = fopen(BASELINE_FILE_PATH, "w");
	if (!fp)
		return;
	fprintf(fp, "{\"iface\":\"%s\",\"bw_mhz\":%d,\"baseline\":%.2f,\"motion_th\":%.2f,\"active_th\":%.2f,\"surge_th\":%.2f}\n",
		ctx->iface, ctx->active_bw_mhz, ctx->baseline,
		ctx->motion_th, ctx->active_th, ctx->surge_th);
	fclose(fp);
}

static void load_baseline(struct daemon_ctx *ctx)
{
	FILE *fp = fopen(BASELINE_FILE_PATH, "r");
	char buf[256];
	float bl = 0.0f, mth = 0.0f, ath = 0.0f, sth = 0.0f;
	if (!fp)
		return;
	if (fgets(buf, sizeof(buf), fp)) {
		char *p1 = strstr(buf, "\"baseline\":");
		char *p2 = strstr(buf, "\"motion_th\":");
		char *p3 = strstr(buf, "\"active_th\":");
		char *p4 = strstr(buf, "\"surge_th\":");
		if (p1 && p2 && p3 && p4 &&
		    sscanf(p1 + 11, "%f", &bl) == 1 &&
		    sscanf(p2 + 12, "%f", &mth) == 1 &&
		    sscanf(p3 + 12, "%f", &ath) == 1 &&
		    sscanf(p4 + 11, "%f", &sth) == 1 &&
		    bl >= 0.0f && mth >= 1.0f && ath > mth && sth > ath) {
			ctx->baseline = bl;
			ctx->motion_th = mth;
			ctx->active_th = ath;
			ctx->surge_th = sth;
			ctx->calibrated = true;
		}
	}
	fclose(fp);
}

static void trigger_webhook(struct daemon_ctx *ctx, int new_state, float act)
{
	time_t now = time(NULL);
	if (!is_valid_webhook_url(ctx->webhook_url))
		return;
	if (new_state < STATE_WALKING)
		return;
	if (now - ctx->last_webhook_ts < ctx->webhook_cooldown)
		return;

	ctx->last_webhook_ts = now;
	pid_t pid = fork();
	if (pid == 0) {
		char payload[256];
		const char *label = (new_state == STATE_SURGE) ? "surge" : "walking";
		snprintf(payload, sizeof(payload),
			 "{\"event\":\"%s\",\"state\":%d,\"activity\":%.2f,\"iface\":\"%s\",\"ts\":%ld}",
			 label, new_state, act, ctx->iface, (long)now);
		int devnull = open("/dev/null", O_RDWR);
		if (devnull >= 0) {
			dup2(devnull, STDOUT_FILENO);
			dup2(devnull, STDERR_FILENO);
			if (devnull > 2) close(devnull);
		}
		execlp("uclient-fetch", "uclient-fetch", "-q", "-T", "5",
		       "--post-data", payload, "-O", "/dev/null",
		       ctx->webhook_url, (char *)NULL);
		_exit(127);
	}
}

static void update_classification(struct daemon_ctx *ctx, uint64_t tnow)
{
	if (ctx->calibrating) {
		if (count_active_chains(ctx, tnow) > 0 && ctx->ema_score > 0.0f &&
		    ctx->cal_n < MAX_CAL_SAMPLES) {
			ctx->cal_samples[ctx->cal_n++] = ctx->ema_score;
		}
		if (tnow - ctx->cal_start_ms >= (uint64_t)CAL_DURATION_SEC * 1000ULL) {
			if (ctx->cal_n >= 5) {
				qsort(ctx->cal_samples, (size_t)ctx->cal_n, sizeof(float), cmp_float);
				int idx80 = (int)((ctx->cal_n - 1) * 0.80f);
				float p80 = ctx->cal_samples[idx80];
				double mean = 0.0;
				for (int i = 0; i < ctx->cal_n; i++) mean += (double)ctx->cal_samples[i];
				mean /= (double)ctx->cal_n;
				double var = 0.0;
				for (int i = 0; i < ctx->cal_n; i++) {
					double d = (double)ctx->cal_samples[i] - mean;
					var += d * d;
				}
				float noise_std = (float)sqrt(var / (double)ctx->cal_n);
				float k = ctx->sens_scale;
				ctx->baseline = p80;
				ctx->motion_th = (ctx->override_motion_th > 0.0f) ? ctx->override_motion_th : fmaxf(3.0f, noise_std * 4.0f + 2.5f) * k;
				ctx->active_th = (ctx->override_active_th > 0.0f) ? ctx->override_active_th : fmaxf(ctx->motion_th * 2.2f, 12.0f * k);
				ctx->surge_th = (ctx->override_surge_th > 0.0f) ? ctx->override_surge_th : fmaxf(ctx->active_th * 2.0f, 28.0f * k);
				ctx->calibrated = true;
				save_baseline(ctx);
			}
			ctx->calibrating = false;
		}
		ctx->activity = 0.0f;
		ctx->state = STATE_STILL;
		return;
	}

	if (count_active_chains(ctx, tnow) == 0) {
		ctx->activity = 0.0f;
		if (tnow - ctx->last_trigger_ms > HOLD_MS)
			ctx->state = STATE_STILL;
		return;
	}

	float activity = fmaxf(0.0f, ctx->ema_score - ctx->baseline);
	ctx->activity = activity;

	int prev_state = ctx->state;
	if (activity >= ctx->surge_th) {
		ctx->state = STATE_SURGE;
		ctx->last_trigger_ms = tnow;
	} else if (activity >= ctx->active_th) {
		if (ctx->state != STATE_SURGE || (tnow - ctx->last_trigger_ms) > HOLD_MS)
			ctx->state = STATE_WALKING;
		ctx->last_trigger_ms = tnow;
	} else if (activity >= ctx->motion_th) {
		if (ctx->state < STATE_WALKING || (tnow - ctx->last_trigger_ms) > HOLD_MS)
			ctx->state = STATE_PRESENCE;
		ctx->last_trigger_ms = tnow;
	} else {
		if ((tnow - ctx->last_trigger_ms) > HOLD_MS)
			ctx->state = STATE_STILL;
	}

	if (ctx->state != prev_state) {
		struct state_event *ev = &ctx->events[ctx->event_head];
		ev->ts = time(NULL);
		ev->from_state = prev_state;
		ev->to_state = ctx->state;
		ev->activity = ctx->activity;
		ctx->event_head = (ctx->event_head + 1) % EVENTS_LEN;
		if (ctx->event_count < EVENTS_LEN)
			ctx->event_count++;
		trigger_webhook(ctx, ctx->state, ctx->activity);
	}
}

static void write_state_json(struct daemon_ctx *ctx, uint64_t tnow)
{
	FILE *fp = fopen(STATE_FILE_TMP, "w");
	if (!fp)
		return;

	int rx_chains = count_active_chains(ctx, tnow);
	int cal_prog = 0;
	if (ctx->calibrating) {
		uint64_t elapsed = tnow - ctx->cal_start_ms;
		cal_prog = (int)((elapsed * 100ULL) / ((uint64_t)CAL_DURATION_SEC * 1000ULL));
		if (cal_prog > 99) cal_prog = 99;
	}

	fprintf(fp, "{\n");
	fprintf(fp, "  \"ts\": %ld,\n", (long)time(NULL));
	fprintf(fp, "  \"iface\": \"%s\",\n", ctx->iface);
	fprintf(fp, "  \"target_mac\": \"%s\",\n", ctx->target_mac_str);
	fprintf(fp, "  \"target_ip\": \"%s\",\n", ctx->target_ip);
	fprintf(fp, "  \"sensitivity\": \"%s\",\n", ctx->sens_name);
	fprintf(fp, "  \"calibrating\": %s,\n", ctx->calibrating ? "true" : "false");
	fprintf(fp, "  \"cal_progress\": %d,\n", cal_prog);
	fprintf(fp, "  \"calibrated\": %s,\n", ctx->calibrated ? "true" : "false");
	fprintf(fp, "  \"state\": %d,\n", ctx->state);
	fprintf(fp, "  \"score\": %.2f,\n", ctx->ema_score);
	fprintf(fp, "  \"top_std_score\": %.2f,\n", ctx->top_std_score);
	fprintf(fp, "  \"corr_score\": %.2f,\n", ctx->corr_score);
	fprintf(fp, "  \"phase_score\": %.2f,\n", ctx->phase_score);
	fprintf(fp, "  \"z_score\": %.2f,\n", ctx->activity);
	fprintf(fp, "  \"base_mean\": %.2f,\n", ctx->baseline);
	fprintf(fp, "  \"motion_th\": %.1f,\n", ctx->motion_th);
	fprintf(fp, "  \"active_th\": %.1f,\n", ctx->active_th);
	fprintf(fp, "  \"surge_th\": %.1f,\n", ctx->surge_th);
	fprintf(fp, "  \"rssi\": %d,\n", ctx->last_rssi);
	fprintf(fp, "  \"snr\": %d,\n", ctx->last_snr);
	fprintf(fp, "  \"bw_mhz\": %d,\n", ctx->active_bw_mhz);
	fprintf(fp, "  \"subcarriers\": %d,\n", ctx->active_subcarriers);
	fprintf(fp, "  \"rx_chains\": %d,\n", rx_chains);
	fprintf(fp, "  \"sample_rate_hz\": %.1f,\n", ctx->sample_rate_hz);
	fprintf(fp, "  \"total_frames\": %llu,\n", (unsigned long long)ctx->total_frames);

	fprintf(fp, "  \"history\": [");
	int start = (ctx->hist_count < HISTORY_LEN) ? 0 : ctx->hist_head;
	for (int i = 0; i < ctx->hist_count; i++) {
		int idx = (start + i) % HISTORY_LEN;
		struct hist_point *hp = &ctx->history[idx];
		fprintf(fp, "%s{\"ts\":%ld,\"score\":%.2f,\"z\":%.2f,\"state\":%d}",
			i ? "," : "", (long)hp->ts, hp->score, hp->activity, hp->state);
	}
	fprintf(fp, "],\n");

	fprintf(fp, "  \"events\": [");
	int estart = (ctx->event_count < EVENTS_LEN) ? 0 : ctx->event_head;
	for (int i = 0; i < ctx->event_count; i++) {
		int idx = (estart + ctx->event_count - 1 - i) % EVENTS_LEN;
		struct state_event *ev = &ctx->events[idx];
		fprintf(fp, "%s{\"ts\":%ld,\"from\":%d,\"to\":%d,\"z\":%.2f}",
			i ? "," : "", (long)ev->ts, ev->from_state, ev->to_state, ev->activity);
	}
	fprintf(fp, "]\n}\n");

	fclose(fp);
	rename(STATE_FILE_TMP, STATE_FILE_PATH);
}

static void sse_init(struct daemon_ctx *ctx)
{
	struct sockaddr_in addr;
	int opt = 1;

	ctx->sse_listen_fd = -1;
	for (int i = 0; i < SSE_MAX_CLIENTS; i++)
		ctx->sse_clients[i] = -1;

	int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0)
		return;
	setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

	memset(&addr, 0, sizeof(addr));
	addr.sin_family = AF_INET;
	addr.sin_addr.s_addr = htonl(INADDR_ANY);
	addr.sin_port = htons(SSE_PORT);

	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
	    listen(fd, 8) != 0) {
		close(fd);
		return;
	}
	ctx->sse_listen_fd = fd;
}

static bool is_lan_origin(const char *origin)
{
	if (!origin || strncmp(origin, "http://", 7) != 0)
		return false;
	const char *host = origin + 7;
	/* Allow RFC1918 private LAN IPs, localhost, and .lan/.local hostnames */
	if (strncmp(host, "192.168.", 8) == 0 ||
	    strncmp(host, "10.", 3) == 0 ||
	    strncmp(host, "127.", 4) == 0 ||
	    strncmp(host, "localhost", 9) == 0)
		return true;
	if (strncmp(host, "172.", 4) == 0) {
		int second = atoi(host + 4);
		if (second >= 16 && second <= 31)
			return true;
	}
	return false;
}

static void sse_accept_pending(struct daemon_ctx *ctx)
{
	if (ctx->sse_listen_fd < 0)
		return;

	for (;;) {
		int cfd = accept4(ctx->sse_listen_fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
		if (cfd < 0)
			break;

		char req[512];
		ssize_t n = recv(cfd, req, sizeof(req) - 1, 0);
		if (n <= 0) {
			close(cfd);
			continue;
		}
		req[n] = '\0';
		if (strncmp(req, "GET /stream", 11) != 0) {
			const char *r404 = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
			(void)send(cfd, r404, strlen(r404), MSG_NOSIGNAL | MSG_DONTWAIT);
			close(cfd);
			continue;
		}

		char cors_hdr[192] = "";
		char *orig = strcasestr(req, "\r\nOrigin:");
		if (orig) {
			orig += 9;
			while (*orig == ' ' || *orig == '\t') orig++;
			char *eol = strstr(orig, "\r\n");
			size_t olen = eol ? (size_t)(eol - orig) : strlen(orig);
			if (olen > 0 && olen < 120) {
				char origin_val[128];
				memcpy(origin_val, orig, olen);
				origin_val[olen] = '\0';
				if (is_lan_origin(origin_val))
					snprintf(cors_hdr, sizeof(cors_hdr),
						 "Access-Control-Allow-Origin: %s\r\nVary: Origin\r\n",
						 origin_val);
			}
		}

		int slot = -1;
		for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
			if (ctx->sse_clients[i] < 0) {
				slot = i;
				break;
			}
		}
		if (slot < 0) {
			close(ctx->sse_clients[0]);
			slot = 0;
		}

		char hdr[512];
		int hlen = snprintf(hdr, sizeof(hdr),
			"HTTP/1.1 200 OK\r\n"
			"Content-Type: text/event-stream\r\n"
			"Cache-Control: no-cache\r\n"
			"Connection: keep-alive\r\n"
			"%s\r\n", cors_hdr);
		if (hlen <= 0 || hlen >= (int)sizeof(hdr) ||
		    send(cfd, hdr, (size_t)hlen, MSG_NOSIGNAL | MSG_DONTWAIT) != hlen) {
			close(cfd);
			continue;
		}
		ctx->sse_clients[slot] = cfd;
	}
}

static void sse_broadcast(struct daemon_ctx *ctx, uint64_t tnow)
{
	bool any = false;
	for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
		if (ctx->sse_clients[i] >= 0) {
			any = true;
			break;
		}
	}
	if (!any)
		return;

	int rx_chains = count_active_chains(ctx, tnow);
	int cal_prog = 0;
	if (ctx->calibrating) {
		uint64_t elapsed = tnow - ctx->cal_start_ms;
		cal_prog = (int)((elapsed * 100ULL) / ((uint64_t)CAL_DURATION_SEC * 1000ULL));
		if (cal_prog > 99) cal_prog = 99;
	}

	char buf[2048];
	int pos = snprintf(buf, sizeof(buf),
		"data: {\"ts\":%ld,\"iface\":\"%s\",\"target_mac\":\"%s\",\"sensitivity\":\"%s\","
		"\"calibrating\":%s,\"cal_progress\":%d,\"calibrated\":%s,"
		"\"state\":%d,\"score\":%.2f,\"z_score\":%.2f,"
		"\"base_mean\":%.2f,\"motion_th\":%.1f,\"active_th\":%.1f,\"surge_th\":%.1f,"
		"\"rssi\":%d,\"snr\":%d,\"bw_mhz\":%d,\"subcarriers\":%d,\"rx_chains\":%d,"
		"\"sample_rate_hz\":%.1f,\"total_frames\":%llu,\"events\":[",
		(long)time(NULL), ctx->iface, ctx->target_mac_str, ctx->sens_name,
		ctx->calibrating ? "true" : "false", cal_prog, ctx->calibrated ? "true" : "false",
		ctx->state, ctx->ema_score, ctx->activity,
		ctx->baseline, ctx->motion_th, ctx->active_th, ctx->surge_th,
		ctx->last_rssi, ctx->last_snr, ctx->active_bw_mhz, ctx->active_subcarriers,
		rx_chains, ctx->sample_rate_hz, (unsigned long long)ctx->total_frames);

	if (pos < 0 || pos >= (int)sizeof(buf) - 16)
		return;

	int estart = (ctx->event_count < EVENTS_LEN) ? 0 : ctx->event_head;
	int max_ev = (ctx->event_count < 10) ? ctx->event_count : 10;
	for (int i = 0; i < max_ev && pos < (int)sizeof(buf) - 80; i++) {
		int idx = (estart + ctx->event_count - 1 - i) % EVENTS_LEN;
		struct state_event *ev = &ctx->events[idx];
		int w = snprintf(buf + pos, sizeof(buf) - (size_t)pos,
			"%s{\"ts\":%ld,\"from\":%d,\"to\":%d,\"z\":%.2f}",
			i ? "," : "", (long)ev->ts, ev->from_state, ev->to_state, ev->activity);
		if (w < 0 || pos + w >= (int)sizeof(buf) - 8)
			break;
		pos += w;
	}
	int tail = snprintf(buf + pos, sizeof(buf) - (size_t)pos, "]}\n\n");
	if (tail < 0 || pos + tail >= (int)sizeof(buf))
		return;
	pos += tail;

	for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
		int cfd = ctx->sse_clients[i];
		if (cfd < 0)
			continue;
		ssize_t sent = send(cfd, buf, (size_t)pos, MSG_NOSIGNAL | MSG_DONTWAIT);
		if (sent != (ssize_t)pos) {
			if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
				continue;
			close(cfd);
			ctx->sse_clients[i] = -1;
		}
	}
}

static void sse_close_all(struct daemon_ctx *ctx)
{
	for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
		if (ctx->sse_clients[i] >= 0) {
			close(ctx->sse_clients[i]);
			ctx->sse_clients[i] = -1;
		}
	}
	if (ctx->sse_listen_fd >= 0) {
		close(ctx->sse_listen_fd);
		ctx->sse_listen_fd = -1;
	}
}

int main(int argc, char **argv)
{
	struct daemon_ctx ctx;
	int opt;

	memset(&ctx, 0, sizeof(ctx));
	ctx.sample_hz = 20;
	ctx.sens_scale = 1.0f;
	snprintf(ctx.sens_name, sizeof(ctx.sens_name), "medium");
	ctx.webhook_cooldown = 30;
	ctx.icmp_fd = -1;

	while ((opt = getopt(argc, argv, "i:m:p:Pr:s:w:c:x:y:z:")) != -1) {
		switch (opt) {
		case 'i':
			snprintf(ctx.iface, sizeof(ctx.iface), "%s", optarg);
			break;
		case 'm':
			if (parse_mac(optarg, ctx.target_mac) == 0) {
				ctx.has_mac = true;
				snprintf(ctx.target_mac_str, sizeof(ctx.target_mac_str),
					 "%02x:%02x:%02x:%02x:%02x:%02x",
					 ctx.target_mac[0], ctx.target_mac[1], ctx.target_mac[2],
					 ctx.target_mac[3], ctx.target_mac[4], ctx.target_mac[5]);
			}
			break;
		case 'p':
			snprintf(ctx.target_ip, sizeof(ctx.target_ip), "%s", optarg);
			ctx.probe_enabled = true;
			break;
		case 'P':
			ctx.probe_enabled = true;
			break;
		case 'r':
			ctx.sample_hz = atoi(optarg);
			if (ctx.sample_hz < 5) ctx.sample_hz = 5;
			if (ctx.sample_hz > 100) ctx.sample_hz = 100;
			break;
		case 's':
			if (strcmp(optarg, "low") == 0) {
				ctx.sens_scale = 1.4f;
				snprintf(ctx.sens_name, sizeof(ctx.sens_name), "low");
			} else if (strcmp(optarg, "high") == 0) {
				ctx.sens_scale = 0.65f;
				snprintf(ctx.sens_name, sizeof(ctx.sens_name), "high");
			} else {
				ctx.sens_scale = 1.0f;
				snprintf(ctx.sens_name, sizeof(ctx.sens_name), "medium");
			}
			break;
		case 'w':
			if (is_valid_webhook_url(optarg))
				snprintf(ctx.webhook_url, sizeof(ctx.webhook_url), "%s", optarg);
			break;
		case 'c':
			ctx.webhook_cooldown = atoi(optarg);
			if (ctx.webhook_cooldown < 5) ctx.webhook_cooldown = 5;
			break;
		case 'x':
			ctx.override_motion_th = strtof(optarg, NULL);
			break;
		case 'y':
			ctx.override_active_th = strtof(optarg, NULL);
			break;
		case 'z':
			ctx.override_surge_th = strtof(optarg, NULL);
			break;
		default:
			break;
		}
	}

	if (!ctx.iface[0]) {
		fprintf(stderr, "mtk-csi-daemon: missing -i <iface>\n");
		return 1;
	}

	ctx.active_rx_mode = -1;
	ctx.baseline = 2.5f;
	ctx.motion_th = 6.0f * ctx.sens_scale;
	ctx.active_th = 16.0f * ctx.sens_scale;
	ctx.surge_th = 34.0f * ctx.sens_scale;

	signal(SIGINT, handle_signal);
	signal(SIGTERM, handle_signal);
	signal(SIGUSR1, handle_signal);
	signal(SIGCHLD, SIG_IGN);
	signal(SIGPIPE, SIG_IGN);

	ctx.ifidx = (int)if_nametoindex(ctx.iface);
	if (ctx.ifidx <= 0) {
		fprintf(stderr, "mtk-csi-daemon: interface not found: %s\n", ctx.iface);
		return 1;
	}

	ctx.nl = nl_socket_alloc();
	if (!ctx.nl || genl_connect(ctx.nl) != 0) {
		fprintf(stderr, "mtk-csi-daemon: failed to connect netlink\n");
		if (ctx.nl) nl_socket_free(ctx.nl);
		return 1;
	}
	ctx.nl80211_id = genl_ctrl_resolve(ctx.nl, "nl80211");
	if (ctx.nl80211_id < 0) {
		fprintf(stderr, "mtk-csi-daemon: nl80211 not found\n");
		nl_socket_free(ctx.nl);
		return 1;
	}

	int nl_fd = nl_socket_get_fd(ctx.nl);
	if (nl_fd >= 0)
		fcntl(nl_fd, F_SETFD, FD_CLOEXEC);

	if (ctx.probe_enabled && !ctx.target_ip[0] && ctx.has_mac)
		resolve_ip_from_mac(ctx.target_mac_str, ctx.target_ip, sizeof(ctx.target_ip));

	if (ctx.probe_enabled)
		ctx.icmp_fd = socket(AF_INET, SOCK_RAW | SOCK_CLOEXEC, IPPROTO_ICMP);

	load_baseline(&ctx);
	if (ctx.override_motion_th > 0.0f) ctx.motion_th = ctx.override_motion_th;
	if (ctx.override_active_th > 0.0f) ctx.active_th = ctx.override_active_th;
	if (ctx.override_surge_th > 0.0f) ctx.surge_th = ctx.override_surge_th;
	sse_init(&ctx);
	if (csi_arm(&ctx) != 0)
		fprintf(stderr, "mtk-csi-daemon: warning: initial csi_arm failed on %s\n", ctx.iface);

	uint64_t last_probe_ms = 0;
	uint64_t last_resolve_ms = 0;
	uint64_t last_eval_ms = 0;
	uint64_t last_sse_ms = 0;
	uint64_t last_write_ms = 0;
	uint64_t last_sec_ms = now_ms();
	uint64_t probe_period_ms = (ctx.sample_hz > 0) ? (1000ULL / (uint64_t)ctx.sample_hz) : 100ULL;
	if (probe_period_ms < 20ULL) probe_period_ms = 20ULL;

	while (!g_stop) {
		uint64_t tnow = now_ms();

		if (g_calibrate_req) {
			g_calibrate_req = 0;
			ctx.calibrating = true;
			ctx.cal_start_ms = tnow;
			ctx.cal_n = 0;
			reset_windows(&ctx);
		}

		sse_accept_pending(&ctx);

		if (ctx.probe_enabled && !ctx.target_ip[0] && ctx.has_mac &&
		    tnow - last_resolve_ms >= 5000ULL) {
			resolve_ip_from_mac(ctx.target_mac_str, ctx.target_ip, sizeof(ctx.target_ip));
			last_resolve_ms = tnow;
		}

		if (ctx.icmp_fd >= 0 && ctx.target_ip[0] && tnow - last_probe_ms >= probe_period_ms) {
			send_icmp_probe(&ctx);
			last_probe_ms = tnow;
		}

		poll_csi_dump(&ctx, 32);

		if (tnow - last_eval_ms >= 80ULL) {
			compute_features(&ctx, tnow);
			update_classification(&ctx, tnow);
			last_eval_ms = tnow;
		}

		if (tnow - last_sec_ms >= 1000ULL) {
			double dt = (double)(tnow - last_sec_ms) / 1000.0;
			ctx.sample_rate_hz = (dt > 0.0) ? (float)((double)ctx.frames_this_sec / dt) : 0.0f;
			ctx.frames_this_sec = 0;
			last_sec_ms = tnow;
		}

		if (tnow - last_sse_ms >= 100ULL) {
			sse_broadcast(&ctx, tnow);
			last_sse_ms = tnow;
		}

		if (tnow - last_write_ms >= 500ULL) {
			struct hist_point *hp = &ctx.history[ctx.hist_head];
			hp->ts = time(NULL);
			hp->score = ctx.ema_score;
			hp->activity = ctx.activity;
			hp->state = ctx.state;
			ctx.hist_head = (ctx.hist_head + 1) % HISTORY_LEN;
			if (ctx.hist_count < HISTORY_LEN)
				ctx.hist_count++;

			write_state_json(&ctx, tnow);
			last_write_ms = tnow;
		}

		usleep(15000);
	}

	sse_close_all(&ctx);
	csi_disarm(&ctx);
	unlink(STATE_FILE_PATH);
	if (ctx.icmp_fd >= 0) close(ctx.icmp_fd);
	nl_socket_free(ctx.nl);
	return 0;
}
