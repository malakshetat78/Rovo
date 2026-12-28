#include "report_store.h"

#include <cstdlib>
#include <cstring>

namespace icvsp {

bool ReportStore::fill(Entry& e, uint32_t id, const char* line, size_t n) {
    if (n == 0 || n >= kMaxLine) return false;
    std::memcpy(e.line, line, n);
    e.line[n] = '\0';
    e.id = id;
    e.saved = false;
    e.aside = 0;
    // The lines are made by our own Device, so their layout is fixed. The envelope comes after the event.
    e.pothole = std::strstr(e.line, "\"type\":\"pothole\"") != nullptr;
    e.utc_ms = 0;
    for (const char* p = e.line; (p = std::strstr(p, "\"utc_ms\":")) != nullptr;) {
        p += 9;
        e.utc_ms = std::strtoll(p, nullptr, 10);
    }
    return true;
}

void ReportStore::load() {
    if (!flash_) return;
    for (size_t i = 0; i < kCapacity; ++i) {
        size_t len = 0;
        const ReportFlash::Read r = flash_->read(i, record_, sizeof record_, len);
        if (r == ReportFlash::Read::Empty) continue;
        const uint32_t id = static_cast<uint32_t>(record_[1]) << 24 | static_cast<uint32_t>(record_[2]) << 16 |
                            static_cast<uint32_t>(record_[3]) << 8 | record_[4];
        // An unreadable record is counted and its slot is used again: it cannot be sent to anyone.
        if (r != ReportFlash::Read::Ok || len <= kHeader || len > sizeof record_ || record_[0] != kVersion || id == 0 ||
            !fill(entries_[i], id, reinterpret_cast<const char*>(record_ + kHeader), len - kHeader)) {
            ++stats_.flash_errors;
            continue;
        }
        entries_[i].saved = true;
        if (id >= next_id_) next_id_ = id + 1;
        ++stats_.restored;
    }
}

bool ReportStore::add(const char* line) {
    const size_t n = line ? std::strlen(line) : 0;
    if (n == 0 || n >= kMaxLine) return false;
    size_t slot = 0;
    while (slot < kCapacity && entries_[slot].id != 0) ++slot;
    if (slot == kCapacity) {
        slot = oldest(true);
        if (slot == kCapacity) slot = oldest(false);
        ++stats_.dropped;
    }
    fill(entries_[slot], next_id_++, line, n);
    save(slot);  // replaces a dropped report in one step
    return true;
}

void ReportStore::save(size_t slot) {
    if (!flash_) return;
    Entry& e = entries_[slot];
    const size_t n = std::strlen(e.line);
    record_[0] = kVersion;
    for (int i = 0; i < 4; ++i) record_[1 + i] = static_cast<uint8_t>(e.id >> (24 - 8 * i));
    std::memcpy(record_ + kHeader, e.line, n);
    e.saved = flash_->write(slot, record_, kHeader + n);
    if (!e.saved) ++stats_.flash_errors;
}

void ReportStore::clear(size_t slot) {
    entries_[slot].id = 0;
    entries_[slot].saved = false;
    if (flash_ && !flash_->erase(slot)) ++stats_.flash_errors;
}

size_t ReportStore::oldest(bool keep_potholes) const {
    size_t best = kCapacity;
    for (size_t i = 0; i < kCapacity; ++i) {
        const Entry& e = entries_[i];
        if (e.id == 0 || (keep_potholes && e.pothole)) continue;
        if (best == kCapacity || e.id < entries_[best].id) best = i;
    }
    return best;
}

uint32_t ReportStore::front(char* out) const {
    const Entry* best = nullptr;
    for (const Entry& e : entries_) {
        if (e.id != 0 && e.aside == 0 && (best == nullptr || e.id < best->id)) best = &e;
    }
    if (best == nullptr) return 0;
    std::strcpy(out, best->line);
    return best->id;
}

bool ReportStore::remove(uint32_t id) {
    for (size_t i = 0; id != 0 && i < kCapacity; ++i) {
        if (entries_[i].id != id) continue;
        clear(i);
        return true;
    }
    return false;
}

bool ReportStore::set_aside(uint32_t id) {
    for (Entry& e : entries_) {
        if (id == 0 || e.id != id) continue;
        e.aside = next_aside_++;
        return true;
    }
    return false;
}

bool ReportStore::retry_set_aside() {
    Entry* first = nullptr;
    for (Entry& e : entries_) {
        if (e.id != 0 && e.aside != 0 && (first == nullptr || e.aside < first->aside)) first = &e;
    }
    if (first == nullptr) return false;
    first->aside = 0;
    return true;
}

void ReportStore::maintain(int64_t utc_ms) {
    for (size_t i = 0; i < kCapacity; ++i) {
        const Entry& e = entries_[i];
        if (e.id == 0) continue;
        if (utc_ms > 0 && e.utc_ms > 0 && utc_ms - e.utc_ms > (e.pothole ? kPotholeMaxAgeMs : kOtherMaxAgeMs)) {
            clear(i);
            ++stats_.expired;
        } else if (!e.saved) {
            save(i);
        }
    }
}

size_t ReportStore::size() const {
    size_t n = 0;
    for (const Entry& e : entries_) n += e.id != 0;
    return n;
}

size_t ReportStore::unsaved() const {
    size_t n = 0;
    for (const Entry& e : entries_) n += e.id != 0 && !e.saved;
    return n;
}

}  // namespace icvsp
