#pragma once
// Signed reports waiting for the phone, kept in flash so a power cut or restart does not lose them.
// Adapted from Malak's NVS queue for the first BLE firmware (branch feat/ble-durable-nvs-queue).
//
// Every report is held in RAM and in one flash slot. A report leaves the store in three ways only:
//   remove()   the phone acknowledged it
//   expired    too old for the backend to accept (pothole 48 h, speed bump 14 days, minus a margin)
//   dropped    the store was full: the oldest speed bump goes first. A pothole is more dangerous, and a speed bump is
//              permanent, so other cars will report it again
//
// If the power goes between the ACK and the erase, the report is sent once more after the restart. The backend
// answers "duplicate", so nothing is counted twice. If the flash fails, reports are still delivered from RAM.
//
// A report the phone does not accept is set aside, so it cannot block the reports behind it. It stays in the store and
// is sent again later.
//
// Not thread safe: the caller locks it.
#include <cstddef>
#include <cstdint>

#include "report_queue.h"

namespace icvsp {

// One flash slot per report (NVS on the board, a fake in the tests).
class ReportFlash {
public:
    enum class Read { Ok, Empty, Failed };
    virtual ~ReportFlash() = default;
    // On Ok, len is the size of the record copied into buf (at most cap bytes).
    virtual Read read(size_t slot, uint8_t* buf, size_t cap, size_t& len) = 0;
    // True once the whole record is stored. After a power cut the slot holds the old record or the new one.
    virtual bool write(size_t slot, const uint8_t* buf, size_t len) = 0;
    virtual bool erase(size_t slot) = 0;  // true if the slot is empty afterwards
};

class ReportStore {
public:
    static constexpr size_t kCapacity = 128;  // about two hours of a bad road at one report a minute
    static constexpr size_t kMaxLine = ReportQueue::kMaxLine;
    static constexpr int64_t kPotholeMaxAgeMs = 47LL * 3600 * 1000;
    static constexpr int64_t kOtherMaxAgeMs = 13LL * 24 * 3600 * 1000;

    struct Stats {
        uint32_t restored = 0;      // reports from before the last restart, found by load()
        uint32_t expired = 0;
        uint32_t dropped = 0;       // the store was full
        uint32_t flash_errors = 0;  // failed or unreadable flash operations
    };

    // flash may be null: the store then works from RAM only.
    explicit ReportStore(ReportFlash* flash) : flash_(flash) {}

    // Reads the reports saved before the restart. Call once, before anything else.
    void load();
    // Saves a report. False only if the line is empty or too long. A failed flash write keeps it in RAM.
    bool add(const char* line);
    // Copies the oldest report that is not set aside into out (kMaxLine bytes). Returns its ID, 0 if there is none.
    uint32_t front(char* out) const;
    // The phone has the report. False if it is no longer here (expired or dropped while it was being sent).
    bool remove(uint32_t id);
    // The phone did not accept the report: front() skips it until retry_set_aside(). False if it is no longer here.
    bool set_aside(uint32_t id);
    // Makes one report available again, the one set aside first, so a new report never waits behind several refused
    // ones. False when none is set aside. After a restart all are available: this is kept in RAM only.
    bool retry_set_aside();
    // Call about once a minute: removes expired reports and tries failed flash writes again.
    // utc_ms is the current UTC time, or 0 while it is unknown (nothing expires then).
    void maintain(int64_t utc_ms);

    size_t size() const;
    size_t unsaved() const;  // reports that are only in RAM
    const Stats& stats() const { return stats_; }

private:
    struct Entry {
        uint32_t id = 0;  // 0 = free. Grows with every report, also across restarts, so it gives the order.
        int64_t utc_ms = 0;
        bool pothole = false;
        bool saved = false;
        uint32_t aside = 0;  // 0 = not set aside, otherwise grows each time, so it gives the order
        char line[kMaxLine] = {};
    };
    static constexpr size_t kHeader = 5;  // format version, then the ID (4 bytes, big endian)
    static constexpr uint8_t kVersion = 1;

    static bool fill(Entry& e, uint32_t id, const char* line, size_t n);
    void save(size_t slot);
    void clear(size_t slot);
    size_t oldest(bool keep_potholes) const;  // kCapacity when there is none

    ReportFlash* flash_;
    Entry entries_[kCapacity];
    uint8_t record_[kHeader + kMaxLine] = {};
    uint32_t next_id_ = 1;
    uint32_t next_aside_ = 1;
    Stats stats_;
};

}  // namespace icvsp
