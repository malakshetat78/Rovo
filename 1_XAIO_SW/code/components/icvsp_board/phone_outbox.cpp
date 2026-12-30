#include "phone_outbox.h"

namespace icvsp {

bool PhoneOutbox::next(uint32_t now_ms, char* out) {
    sending_ = Sending::Report;
    if ((id_ = reports_.front(out)) != 0) return true;

    if ((retry_reports_now_ || now_ms - report_refused_ms_ >= retry_ms_) && reports_.retry_set_aside()) {
        sending_ = Sending::RetriedReport;
        id_ = reports_.front(out);
        return true;
    }

    if (beacons_paused_ && now_ms - beacon_refused_ms_ >= retry_ms_) beacons_paused_ = false;
    if (!beacons_paused_ && (id_ = beacons_.front(out)) != 0) {
        sending_ = Sending::Beacon;
        return true;
    }
    sending_ = Sending::Nothing;
    return false;
}

void PhoneOutbox::acked() {
    if (sending_ == Sending::Beacon) {
        beacons_.remove(id_);
    } else if (sending_ != Sending::Nothing) {
        reports_.remove(id_);
        if (sending_ == Sending::RetriedReport) retry_reports_now_ = true;
    }
    sending_ = Sending::Nothing;
}

void PhoneOutbox::not_acked(uint32_t now_ms) {
    if (sending_ == Sending::Beacon) {
        beacons_.move_to_back(id_);
        beacon_refused_ms_ = now_ms;
        beacons_paused_ = true;
    } else if (sending_ != Sending::Nothing) {
        reports_.set_aside(id_);
        report_refused_ms_ = now_ms;
        retry_reports_now_ = false;
    }
    sending_ = Sending::Nothing;
}

}  // namespace icvsp
