// What the ECU sends to the phone next: reports first, then refused reports after a pause, then beacon batches.
#include <unity.h>

#include <memory>
#include <string>

#include "phone_outbox.h"

using namespace icvsp;

namespace {

constexpr uint32_t kPause = 30000;

std::unique_ptr<ReportStore> reports;
std::unique_ptr<BeaconRing> ring;  // ~390 KB: kept off the test's stack
std::unique_ptr<PhoneOutbox> outbox;

void report(const char* id) { TEST_ASSERT_TRUE(reports->add(id)); }
void batch(const std::string& id) { TEST_ASSERT_TRUE(ring->push(id.c_str())); }

std::string next(uint32_t now) {
    char line[ReportStore::kMaxLine];
    return outbox->next(now, line) ? line : "";
}
void expect_next(const char* want, uint32_t now) { TEST_ASSERT_EQUAL_STRING(want, next(now).c_str()); }
void expect_acked(const char* want, uint32_t now) {
    expect_next(want, now);
    outbox->acked();
}
void expect_refused(const char* want, uint32_t now) {
    expect_next(want, now);
    outbox->not_acked(now);
}

}  // namespace

void setUp() {
    reports = std::make_unique<ReportStore>(nullptr);
    ring = std::make_unique<BeaconRing>();
    outbox = std::make_unique<PhoneOutbox>(*reports, *ring, kPause);
}
void tearDown() {}

void test_reports_go_before_beacons() {
    batch("b1");
    batch("b2");
    report("r1");
    expect_acked("r1", 0);
    expect_acked("b1", 0);
    report("r2");
    expect_acked("r2", 0);
    expect_acked("b2", 0);
    expect_next("", 0);
    TEST_ASSERT_EQUAL_size_t(0, reports->size());
    TEST_ASSERT_EQUAL_size_t(0, ring->size());
}

void test_nothing_is_deleted_without_an_ack() {
    report("r1");
    batch("b1");
    expect_next("r1", 0);
    expect_next("r1", 0);  // the BLE task asks again after a failure to send
    outbox->acked();
    expect_refused("b1", 0);
    TEST_ASSERT_EQUAL_size_t(1, ring->size());
    outbox->acked();  // an ACK with nothing being sent changes nothing
    TEST_ASSERT_EQUAL_size_t(1, ring->size());
}

void test_refused_report_lets_the_others_go_and_is_tried_after_a_pause() {
    report("bad");
    report("r2");
    batch("b1");
    batch("b2");
    expect_refused("bad", 1000);
    expect_acked("r2", 2000);
    expect_acked("b1", 3000);
    expect_acked("bad", 1000 + kPause);  // before the next batch
    expect_acked("b2", 1000 + kPause);
}

void test_refused_reports_follow_at_once_when_the_phone_accepts_again() {
    for (const char* id : {"r1", "r2", "r3"}) report(id);
    for (const char* id : {"r1", "r2", "r3"}) expect_refused(id, 1000);
    expect_next("", 1000 + kPause - 1);
    expect_acked("r1", 1000 + kPause);
    expect_acked("r2", 1000 + kPause);
    expect_refused("r3", 1000 + kPause);  // refusing again: pause again
    expect_next("", 1000 + kPause);
    expect_acked("r3", 1000 + 2 * kPause);
}

void test_refused_batch_pauses_beacons_only_and_goes_to_the_back() {
    batch("bad");
    batch("b2");
    expect_refused("bad", 1000);
    expect_next("", 1000 + kPause - 1);
    report("new");
    expect_acked("new", 1000 + kPause - 1);  // a hazard never waits for the pause
    expect_acked("b2", 1000 + kPause);
    expect_acked("bad", 1000 + kPause);
}

void test_pause_works_when_the_clock_wraps() {
    batch("b1");
    expect_refused("b1", 0xFFFFFF00u);
    expect_next("", 0x100u);
    expect_acked("b1", 0xFFFFFF00u + kPause);
}

void test_full_ring_overwrites_the_oldest_batch() {
    for (size_t i = 0; i < BeaconRing::kCapacity + 2; ++i) batch("b" + std::to_string(i));
    TEST_ASSERT_EQUAL_size_t(BeaconRing::kCapacity, ring->size());
    TEST_ASSERT_EQUAL_UINT32(2, ring->dropped());
    expect_acked("b2", 0);
}

void test_late_answer_for_an_overwritten_batch_does_not_touch_another_one() {
    for (size_t i = 0; i < BeaconRing::kCapacity; ++i) batch("b" + std::to_string(i));
    expect_next("b0", 0);
    batch("new");  // overwrites b0 while it is being sent
    outbox->acked();
    TEST_ASSERT_EQUAL_size_t(BeaconRing::kCapacity, ring->size());
    expect_next("b1", 0);
    batch("newer");
    outbox->not_acked(0);
    expect_acked("b2", kPause);
}

void test_refused_batch_in_a_full_ring_is_kept() {
    for (size_t i = 0; i < BeaconRing::kCapacity; ++i) batch("b" + std::to_string(i));
    expect_refused("b0", 0);
    TEST_ASSERT_EQUAL_size_t(BeaconRing::kCapacity, ring->size());
    for (size_t i = 1; i < BeaconRing::kCapacity; ++i) expect_acked(("b" + std::to_string(i)).c_str(), kPause);
    expect_acked("b0", kPause);
    expect_next("", kPause);
}

void test_ring_refuses_empty_and_too_long_lines() {
    TEST_ASSERT_FALSE(ring->push(nullptr));
    TEST_ASSERT_FALSE(ring->push(""));
    TEST_ASSERT_FALSE(ring->push(std::string(ReportStore::kMaxLine, 'x').c_str()));
    TEST_ASSERT_TRUE(ring->push(std::string(ReportStore::kMaxLine - 1, 'x').c_str()));
    TEST_ASSERT_EQUAL_size_t(1, ring->size());
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_reports_go_before_beacons);
    RUN_TEST(test_nothing_is_deleted_without_an_ack);
    RUN_TEST(test_refused_report_lets_the_others_go_and_is_tried_after_a_pause);
    RUN_TEST(test_refused_reports_follow_at_once_when_the_phone_accepts_again);
    RUN_TEST(test_refused_batch_pauses_beacons_only_and_goes_to_the_back);
    RUN_TEST(test_pause_works_when_the_clock_wraps);
    RUN_TEST(test_full_ring_overwrites_the_oldest_batch);
    RUN_TEST(test_late_answer_for_an_overwritten_batch_does_not_touch_another_one);
    RUN_TEST(test_refused_batch_in_a_full_ring_is_kept);
    RUN_TEST(test_ring_refuses_empty_and_too_long_lines);
    return UNITY_END();
}
