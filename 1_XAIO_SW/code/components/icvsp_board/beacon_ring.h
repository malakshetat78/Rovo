#pragma once
#include <cstddef>
#include <cstdint>

#include "report_queue.h"

namespace icvsp {

// Signed beacon batches waiting for the phone, oldest first. RAM only: a batch every ten seconds would wear the flash,
// and losing a position costs far less than losing a report. When it is full the oldest batch is overwritten.
// Not thread safe: the caller locks it.
class BeaconRing {
public:
    static constexpr size_t kCapacity = 360;  // one hour of driving at one batch every 10 s (about 390 KB)

    bool push(const char* line);              // false if the line is empty or too long
    uint32_t front(char* out) const;          // copies the oldest batch (kMaxLine bytes). Returns its ID, 0 if none
    bool remove(uint32_t id);                 // false if it was overwritten while it was being sent
    void move_to_back(uint32_t id);           // so a batch the phone refuses cannot block the others

    size_t size() const { return next_ - first_; }
    uint32_t dropped() const { return dropped_; }

private:
    char* slot(uint32_t id) { return slots_[id % kCapacity]; }

    char slots_[kCapacity][ReportQueue::kMaxLine] = {};
    uint32_t first_ = 1, next_ = 1;           // IDs of the oldest batch and of the next one
    uint32_t dropped_ = 0;
};

}  // namespace icvsp
