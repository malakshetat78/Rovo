// Reports waiting for the phone: kept in flash across power cuts, removed after an ACK, expired or dropped when full.
#include <unity.h>

#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "report_store.h"

using namespace icvsp;

namespace {

constexpr int64_t kNow = 1790000000000LL;
constexpr int64_t kHour = 3600LL * 1000;

struct FakeFlash : ReportFlash {
    std::map<size_t, std::string> slots;
    bool fail_write = false, fail_erase = false;
    int writes = 0;
    Read read(size_t slot, uint8_t* buf, size_t cap, size_t& len) override {
        const auto it = slots.find(slot);
        if (it == slots.end()) return Read::Empty;
        if (it->second.size() > cap) return Read::Failed;
        len = it->second.size();
        std::memcpy(buf, it->second.data(), len);
        return Read::Ok;
    }
    bool write(size_t slot, const uint8_t* buf, size_t len) override {
        ++writes;
        if (fail_write) return false;
        slots[slot].assign(reinterpret_cast<const char*>(buf), len);
        return true;
    }
    bool erase(size_t slot) override {
        if (fail_erase) return false;
        slots.erase(slot);
        return true;
    }
};

FakeFlash* flash;
std::unique_ptr<ReportStore> store;  // ~143 KB: kept off the test's stack

// A power cut: the RAM copy is gone, only the flash is left.
void restart() {
    store = std::make_unique<ReportStore>(flash);
    store->load();
}

// A report line as Device builds it, reduced to the fields the store reads.
std::string L(const std::string& id, const char* type = "speed_bump", int64_t utc_ms = kNow) {
    return "{\"event\":{\"type\":\"" + std::string(type) + "\"},\"sender\":\"car\",\"msg_id\":\"" + id +
           "\",\"utc_ms\":" + std::to_string(utc_ms) + ",\"signature\":\"00\"}";
}
void add(const std::string& line) { TEST_ASSERT_TRUE(store->add(line.c_str())); }

// Sends everything as the BLE task does: front, ACK, remove.
std::vector<std::string> deliver_all() {
    std::vector<std::string> out;
    char line[ReportStore::kMaxLine];
    while (const uint32_t id = store->front(line)) {
        out.push_back(line);
        TEST_ASSERT_TRUE(store->remove(id));
    }
    return out;
}
void expect(const std::vector<std::string>& want, const std::vector<std::string>& got) {
    TEST_ASSERT_EQUAL_size_t(want.size(), got.size());
    for (size_t i = 0; i < want.size(); ++i) TEST_ASSERT_EQUAL_STRING(want[i].c_str(), got[i].c_str());
}

}  // namespace

void setUp() {
    flash = new FakeFlash();
    restart();
}
void tearDown() {
    store.reset();
    delete flash;
}

void test_five_waiting_reports_survive_a_power_cut_and_arrive_once() {
    std::vector<std::string> want;
    for (int i = 1; i <= 5; ++i) {
        want.push_back(L("r" + std::to_string(i)));
        add(want.back());
    }
    restart();
    TEST_ASSERT_EQUAL_UINT32(5, store->stats().restored);
    expect(want, deliver_all());
    TEST_ASSERT_EQUAL_size_t(0, flash->slots.size());
    restart();
    TEST_ASSERT_EQUAL_size_t(0, store->size());
}

void test_order_is_kept_when_slots_are_reused_across_restarts() {
    add(L("a"));
    add(L("b"));
    char line[ReportStore::kMaxLine];
    TEST_ASSERT_TRUE(store->remove(store->front(line)));  // frees the first slot
    add(L("c"));                                          // takes it
    restart();
    add(L("d"));
    expect({L("b"), L("c"), L("d")}, deliver_all());
}

void test_report_stays_until_the_phone_acknowledges_it() {
    add(L("a"));
    char line[ReportStore::kMaxLine];
    const uint32_t id = store->front(line);
    TEST_ASSERT_EQUAL_UINT32(id, store->front(line));  // no ACK: the same report again
    restart();                                         // power cut while sending
    TEST_ASSERT_EQUAL_UINT32(id, store->front(line));
    TEST_ASSERT_EQUAL_STRING(L("a").c_str(), line);
    TEST_ASSERT_TRUE(store->remove(id));
    TEST_ASSERT_FALSE(store->remove(id));
    TEST_ASSERT_FALSE(store->remove(0));
    TEST_ASSERT_EQUAL_UINT32(0, store->front(line));
}

void test_lost_erase_sends_the_same_bytes_again_after_a_restart() {
    add(L("a"));
    flash->fail_erase = true;  // the power goes between the ACK and the erase
    expect({L("a")}, deliver_all());
    TEST_ASSERT_EQUAL_UINT32(1, store->stats().flash_errors);
    flash->fail_erase = false;
    restart();
    expect({L("a")}, deliver_all());  // identical, so the backend answers "duplicate"
}

void test_expired_reports_are_removed_and_counted() {
    add(L("old-pothole", "pothole", kNow - 47 * kHour - 1));
    add(L("pothole", "pothole", kNow - 47 * kHour));
    add(L("old-bump", "speed_bump", kNow - 13 * 24 * kHour - 1));
    add(L("bump", "speed_bump", kNow - 13 * 24 * kHour));
    restart();
    store->maintain(0);  // time not known yet: nothing expires
    TEST_ASSERT_EQUAL_size_t(4, store->size());
    store->maintain(kNow);
    TEST_ASSERT_EQUAL_UINT32(2, store->stats().expired);
    TEST_ASSERT_EQUAL_size_t(2, flash->slots.size());
    expect({L("pothole", "pothole", kNow - 47 * kHour), L("bump", "speed_bump", kNow - 13 * 24 * kHour)},
           deliver_all());
}

void test_full_store_drops_the_oldest_speed_bump_before_any_pothole() {
    add(L("pothole-0", "pothole"));
    add(L("bump-1"));
    for (size_t i = 2; i < ReportStore::kCapacity; ++i) add(L("pothole-" + std::to_string(i), "pothole"));
    add(L("new-1", "pothole"));  // replaces the speed bump, although pothole-0 is older
    add(L("new-2", "pothole"));  // no speed bump left: replaces the oldest pothole
    TEST_ASSERT_EQUAL_UINT32(2, store->stats().dropped);
    restart();
    const auto got = deliver_all();
    TEST_ASSERT_EQUAL_size_t(ReportStore::kCapacity, got.size());
    TEST_ASSERT_EQUAL_STRING(L("pothole-2", "pothole").c_str(), got.front().c_str());
    TEST_ASSERT_EQUAL_STRING(L("new-2", "pothole").c_str(), got.back().c_str());
}

void test_report_dropped_while_sending_does_not_delete_another_one() {
    char line[ReportStore::kMaxLine];
    for (size_t i = 0; i < ReportStore::kCapacity; ++i) add(L("r" + std::to_string(i)));
    const uint32_t sending = store->front(line);
    add(L("new"));                                // takes the slot of the report being sent
    TEST_ASSERT_FALSE(store->remove(sending));    // its late ACK
    TEST_ASSERT_EQUAL_size_t(ReportStore::kCapacity, store->size());
}

void test_report_the_phone_refuses_does_not_block_the_others() {
    add(L("refused"));
    add(L("b"));
    char line[ReportStore::kMaxLine];
    const uint32_t refused = store->front(line);
    TEST_ASSERT_TRUE(store->set_aside(refused));
    add(L("c"));
    expect({L("b"), L("c")}, deliver_all());
    TEST_ASSERT_EQUAL_size_t(1, store->size());  // kept, not deleted
    add(L("new"));                               // detected during the pause: does not wait for the refused one
    expect({L("new")}, deliver_all());
    TEST_ASSERT_TRUE(store->retry_set_aside());
    TEST_ASSERT_FALSE(store->retry_set_aside());
    expect({L("refused")}, deliver_all());
    TEST_ASSERT_EQUAL_size_t(0, flash->slots.size());
}

void test_refused_reports_take_turns_and_a_new_report_waits_for_one_at_most() {
    char line[ReportStore::kMaxLine];
    for (const char* id : {"r1", "r2", "r3"}) add(L(id));
    for (int i = 0; i < 3; ++i) TEST_ASSERT_TRUE(store->set_aside(store->front(line)));
    TEST_ASSERT_EQUAL_UINT32(0, store->front(line));
    TEST_ASSERT_TRUE(store->retry_set_aside());
    const uint32_t r1 = store->front(line);
    TEST_ASSERT_EQUAL_STRING(L("r1").c_str(), line);
    add(L("new"));                            // detected while r1 is being sent
    TEST_ASSERT_TRUE(store->set_aside(r1));   // refused again
    expect({L("new")}, deliver_all());        // before r2 and r3
    for (const char* id : {"r2", "r3", "r1"}) {
        TEST_ASSERT_TRUE(store->retry_set_aside());
        expect({L(id)}, deliver_all());
    }
    TEST_ASSERT_FALSE(store->retry_set_aside());
}

void test_report_set_aside_survives_a_restart_and_still_expires() {
    add(L("a", "pothole", kNow - 47 * kHour - 1));
    add(L("b"));
    char line[ReportStore::kMaxLine];
    const uint32_t a = store->front(line);
    TEST_ASSERT_TRUE(store->set_aside(a));
    restart();
    TEST_ASSERT_EQUAL_UINT32(a, store->front(line));  // offered again, in the original order
    TEST_ASSERT_TRUE(store->set_aside(a));
    store->maintain(kNow);
    TEST_ASSERT_EQUAL_UINT32(1, store->stats().expired);
    TEST_ASSERT_FALSE(store->set_aside(a));  // no longer here
    TEST_ASSERT_FALSE(store->set_aside(0));
    add(L("c"));  // takes the slot of the expired report, and is not set aside itself
    expect({L("b"), L("c")}, deliver_all());
}

void test_failed_flash_write_is_delivered_from_ram_and_tried_again() {
    flash->fail_write = true;
    add(L("a"));
    TEST_ASSERT_EQUAL_size_t(1, store->unsaved());
    char line[ReportStore::kMaxLine];
    TEST_ASSERT_NOT_EQUAL(0, store->front(line));
    flash->fail_write = false;
    store->maintain(0);
    TEST_ASSERT_EQUAL_size_t(0, store->unsaved());
    const int writes = flash->writes;
    store->maintain(0);
    TEST_ASSERT_EQUAL_INT(writes, flash->writes);  // a saved report is not written again: flash wear
    restart();
    expect({L("a")}, deliver_all());
}

void test_store_without_flash_works_from_ram() {
    ReportStore* ram = new ReportStore(nullptr);
    ram->load();
    char line[ReportStore::kMaxLine];
    TEST_ASSERT_TRUE(ram->add(L("a").c_str()));
    TEST_ASSERT_EQUAL_size_t(1, ram->unsaved());
    TEST_ASSERT_TRUE(ram->remove(ram->front(line)));
    TEST_ASSERT_EQUAL_UINT32(0, ram->stats().flash_errors);
    delete ram;
}

void test_unreadable_records_are_skipped_and_their_slots_used_again() {
    add(L("a"));
    add(L("b"));
    flash->slots[0][0] = 9;                                  // unknown format
    flash->slots[2] = std::string(4, '\1');                  // too short
    flash->slots[3] = std::string("\1\0\0\0\0x", 6);         // no ID
    flash->slots[4] = std::string(2000, 'x');                // too long
    restart();
    TEST_ASSERT_EQUAL_UINT32(4, store->stats().flash_errors);
    add(L("c"));
    restart();
    expect({L("b"), L("c")}, deliver_all());
}

void test_empty_and_too_long_lines_are_refused_and_the_longest_fits() {
    TEST_ASSERT_FALSE(store->add(nullptr));
    TEST_ASSERT_FALSE(store->add(""));
    TEST_ASSERT_FALSE(store->add(std::string(ReportStore::kMaxLine, 'x').c_str()));
    TEST_ASSERT_EQUAL_size_t(0, store->size());
    const std::string longest(ReportStore::kMaxLine - 1, 'x');
    add(longest);
    restart();
    expect({longest}, deliver_all());
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_five_waiting_reports_survive_a_power_cut_and_arrive_once);
    RUN_TEST(test_order_is_kept_when_slots_are_reused_across_restarts);
    RUN_TEST(test_report_stays_until_the_phone_acknowledges_it);
    RUN_TEST(test_lost_erase_sends_the_same_bytes_again_after_a_restart);
    RUN_TEST(test_expired_reports_are_removed_and_counted);
    RUN_TEST(test_full_store_drops_the_oldest_speed_bump_before_any_pothole);
    RUN_TEST(test_report_dropped_while_sending_does_not_delete_another_one);
    RUN_TEST(test_report_the_phone_refuses_does_not_block_the_others);
    RUN_TEST(test_refused_reports_take_turns_and_a_new_report_waits_for_one_at_most);
    RUN_TEST(test_report_set_aside_survives_a_restart_and_still_expires);
    RUN_TEST(test_failed_flash_write_is_delivered_from_ram_and_tried_again);
    RUN_TEST(test_store_without_flash_works_from_ram);
    RUN_TEST(test_unreadable_records_are_skipped_and_their_slots_used_again);
    RUN_TEST(test_empty_and_too_long_lines_are_refused_and_the_longest_fits);
    return UNITY_END();
}
