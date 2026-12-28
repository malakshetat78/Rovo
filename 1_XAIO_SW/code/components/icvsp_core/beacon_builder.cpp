#include "beacon_builder.h"

#include <cstdio>

#include "bump_detector.h"
#include "event_builder.h"

namespace icvsp {

void BeaconBuilder::on_imu(uint32_t t_ms) {
    if (have_imu_ && t_ms - last_imu_ms_ > kMaxImuGapMs) working_ = false;
    have_imu_ = true;
    last_imu_ms_ = t_ms;
}

void BeaconBuilder::on_position(uint32_t now_ms, const GnssFix& fix, bool calibrated) {
    const uint32_t step = now_ms - last_position_ms_;
    if (have_position_ && step < kMinStepMs) return;
    if (!have_position_ || step > kMaxStepMs) working_ = false;
    if (!have_imu_ || now_ms - last_imu_ms_ > kMaxImuGapMs) working_ = false;
    have_position_ = true;
    last_position_ms_ = now_ms;

    const bool usable = fix.valid && fix.utc_ms > 0 && fix.utc_ms < kMaxUtcMs && fix.acc_m > 0 &&
                        fix.acc_m <= kMaxAccM && fix.speed_kmh >= kMovingKmh && fix.speed_kmh <= 500.0f &&
                        n_ < kMaxPoints && (n_ == 0 || fix.utc_ms > points_[n_ - 1].utc_ms);
    if (!usable) {
        working_ = false;
        return;
    }
    const bool on = working_ && calibrated && fix.speed_kmh >= BumpConfig{}.min_speed_kmh && fix.acc_m <= kPassAccM;
    if (n_ == 0) first_ms_ = now_ms;
    points_[n_++] = {fix.utc_ms, fix.lat, fix.lon, fix.speed_kmh / 3.6f, heading_0_360(fix.heading_deg), on};
    working_ = true;
}

bool BeaconBuilder::ready(uint32_t now_ms) const {
    return n_ == kMaxPoints || (n_ > 0 && now_ms - first_ms_ >= kMaxWaitMs);
}

size_t BeaconBuilder::build(char* buf, size_t cap, char* msg_id, size_t msg_id_cap, int64_t& utc_ms) {
    if (n_ == 0) return 0;
    const unsigned long boot = boot_id_, seq = seq_;
    int len = std::snprintf(buf, cap,
                            "{\"schema_version\":1,\"device_id\":\"%s\",\"boot_id\":%lu,\"batch_seq\":%lu,"
                            "\"points\":[",
                            device_id_, boot, seq);
    for (size_t i = 0; i < n_ && len > 0 && static_cast<size_t>(len) < cap; ++i) {
        const Point& p = points_[i];
        len += std::snprintf(buf + len, cap - len, "%s[%lld,%.6f,%.6f,%.1f,%.1f,%s]", i ? "," : "",
                             static_cast<long long>(p.utc_ms), p.lat, p.lon, p.speed_mps, p.heading_deg,
                             p.detector_on ? "true" : "false");
    }
    utc_ms = points_[n_ - 1].utc_ms;
    n_ = 0;
    if (len < 0 || static_cast<size_t>(len) + 2 >= cap) return 0;
    buf[len++] = ']';
    buf[len++] = '}';
    buf[len] = '\0';
    std::snprintf(msg_id, msg_id_cap, "%s-%lu-b%lu", device_id_, boot, seq);
    ++seq_;
    return static_cast<size_t>(len);
}

}  // namespace icvsp
