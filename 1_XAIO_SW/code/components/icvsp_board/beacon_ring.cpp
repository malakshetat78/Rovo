#include "beacon_ring.h"

#include <cstring>

namespace icvsp {

bool BeaconRing::push(const char* line) {
    const size_t n = line ? std::strlen(line) : 0;
    if (n == 0 || n >= ReportQueue::kMaxLine) return false;
    if (size() == kCapacity) {
        ++first_;
        ++dropped_;
    }
    std::memcpy(slot(next_++), line, n + 1);
    return true;
}

uint32_t BeaconRing::front(char* out) const {
    if (size() == 0) return 0;
    std::strcpy(out, slots_[first_ % kCapacity]);
    return first_;
}

bool BeaconRing::remove(uint32_t id) {
    if (size() == 0 || id != first_) return false;
    ++first_;
    return true;
}

void BeaconRing::move_to_back(uint32_t id) {
    if (size() == 0 || id != first_) return;
    ++first_;
    if (slot(next_) != slot(id)) std::strcpy(slot(next_), slot(id));  // the same slot when the ring was full
    ++next_;
}

}  // namespace icvsp
