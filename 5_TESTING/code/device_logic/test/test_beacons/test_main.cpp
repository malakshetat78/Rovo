// The car's positions, collected into signed batches: which points are sent, when detector_on may be true, and the
// exact bytes the backend accepts.
#include <unity.h>

#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "device.h"
#include "signer.h"

using namespace icvsp;

namespace {

constexpr int64_t kUtc = 1789999980000LL;  // 20 s before the clock of the backend tests

std::vector<std::string> lines;
void keep(const char* line, void*) { lines.emplace_back(line); }
void no_report(const char*, void*) { TEST_FAIL_MESSAGE("no hazard in this drive"); }

// A car going east at a steady speed, with 100 Hz IMU samples and one GNSS position a second.
struct Car {
    uint8_t seed[32];
    Device device;
    uint32_t now = 0;
    GnssFix fix{true, 30.0444, 31.2357, 2.5f, 36.0f, 90.0f, kUtc};
    bool imu = true, calibrated = true;

    explicit Car(const char* id = "car-a", uint32_t boot = 1)
        : device(id, boot, fill(seed), no_report, nullptr) {
        lines.clear();
        device.set_beacon_sink(keep, nullptr);
    }
    static uint8_t* fill(uint8_t* s) {
        std::memset(s, 0x11, 32);
        return s;
    }
    void wait(uint32_t ms) {
        for (uint32_t end = now + ms; now < end;) {
            now += 10;
            fix.utc_ms += 10;
            if (imu) device.on_imu({now, 0, 0, 9.81f}, fix);
            device.poll_beacons(now);
        }
    }
    void position() {
        device.on_position(now, fix, calibrated);
        device.poll_beacons(now);
    }
    void drive(int seconds) {
        for (int i = 0; i < seconds; ++i) {
            position();
            wait(1000);
            fix.lon += fix.speed_kmh / 3.6 / 96370.0;
        }
    }
    // Everything collected so far, also a batch that is not full.
    std::vector<std::string> finish() {
        fix.valid = false;
        wait(BeaconBuilder::kMaxWaitMs);
        return lines;
    }
};

std::string points(const std::string& line) {
    const size_t a = line.find("\"points\":[") + 10;
    return line.substr(a, line.find("]},\"sender\"") - a);
}
// detector_on of every point in order, e.g. "0111"
std::string flags(const std::vector<std::string>& all) {
    std::string out;
    for (const std::string& line : all) {
        const std::string p = points(line);
        for (size_t i = 0; i < p.size(); ++i) {
            if (p.compare(i, 5, "true]") == 0) out += '1';
            if (p.compare(i, 6, "false]") == 0) out += '0';
        }
    }
    return out;
}
void expect_flags(const char* want, Car& car) { TEST_ASSERT_EQUAL_STRING(want, flags(car.finish()).c_str()); }

}  // namespace

void setUp() {}
void tearDown() {}

void test_ten_seconds_of_driving_make_the_batch_the_backend_accepts() {
    Car car;
    car.drive(20);
    TEST_ASSERT_EQUAL_size_t(2, lines.size());
    // The backend tests read the same file, so the two sides cannot drift apart.
    std::ifstream file("../verification/golden/device_beacons_v1.jsonl");
    std::string golden;
    for (const std::string& line : lines) {
        TEST_ASSERT_TRUE_MESSAGE(static_cast<bool>(std::getline(file, golden)), "golden file missing or too short");
        if (!golden.empty() && golden.back() == '\r') golden.pop_back();
        TEST_ASSERT_EQUAL_STRING(golden.c_str(), line.c_str());
    }
}

void test_signature_covers_the_batch_and_is_not_valid_as_a_report() {
    Car car;
    car.drive(10);
    const std::string& line = lines.at(0);
    const size_t a = std::strlen("{\"beacons\":"), b = line.find(",\"sender\":");
    const size_t s = line.find("\"signature\":\"") + 13;
    const std::string batch = line.substr(a, b - a);
    uint8_t sig[64];
    TEST_ASSERT_TRUE(from_hex(line.substr(s, 128).c_str(), sig, 64));
    const MessageHeader h{"car-a", "car-a-1-b1", kUtc + 9000};
    const uint8_t* bytes = reinterpret_cast<const uint8_t*>(batch.data());
    TEST_ASSERT_TRUE(verify_message(car.device.public_key(), h, bytes, batch.size(), sig, kBeaconDomain));
    TEST_ASSERT_FALSE(verify_message(car.device.public_key(), h, bytes, batch.size(), sig));
}

void test_nothing_is_made_without_a_sink() {
    Car car;
    car.device.set_beacon_sink(nullptr, nullptr);
    car.drive(12);
    TEST_ASSERT_EQUAL_size_t(0, car.finish().size());
}

void test_detector_on_starts_with_the_second_point() {
    Car car;  // nobody knows what happened before the first point
    car.drive(4);
    expect_flags("0111", car);
}

void test_detector_is_off_below_its_speed_limit() {
    Car car;
    car.drive(3);
    car.fix.speed_kmh = 6.0f;  // braking hard for a hole: the detector ignores jolts at this speed
    car.drive(2);
    car.fix.speed_kmh = 36.0f;
    car.drive(2);
    expect_flags("0110011", car);
}

void test_standing_still_is_not_sent_and_breaks_the_chain() {
    Car car;
    car.drive(3);
    car.fix.speed_kmh = 1.0f;
    car.drive(1);
    car.fix.speed_kmh = 36.0f;
    car.drive(2);
    // Only 2 s between the points around the stop, so the first one after it must not say "on".
    expect_flags("01101", car);
}

void test_lost_imu_samples_turn_the_next_point_off() {
    Car car;
    car.drive(3);
    car.position();
    car.wait(300);
    car.imu = false;
    car.wait(200);  // 200 ms without a sample, then the sensor is back before the next position
    car.imu = true;
    car.wait(500);
    car.drive(2);
    expect_flags("011101", car);
}

void test_missing_sensor_restart_or_calibration_means_off() {
    Car no_imu;
    no_imu.imu = false;
    no_imu.drive(3);
    expect_flags("000", no_imu);
    Car raw;
    raw.calibrated = false;
    raw.drive(3);
    expect_flags("000", raw);
    Car restarted;
    restarted.drive(2);
    restarted.device.reset_imu();
    restarted.drive(2);
    expect_flags("0101", restarted);
}

void test_a_missed_position_turns_the_next_point_off() {
    Car car;
    car.drive(2);
    car.wait(1000);  // one GNSS sentence lost
    car.drive(2);
    expect_flags("0101", car);
}

void test_poor_accuracy_is_off_and_a_useless_position_is_not_sent() {
    Car car;
    car.drive(2);
    car.fix.acc_m = 13.0f;  // may be the next street
    car.drive(1);
    car.fix.acc_m = 31.0f;  // the engine cannot place it at all
    car.drive(1);
    car.fix.acc_m = 2.5f;
    car.drive(2);
    expect_flags("01001", car);
}

void test_a_batch_that_does_not_fill_is_sent_after_a_wait() {
    Car car;
    car.drive(3);
    car.fix.speed_kmh = 0.0f;
    car.drive(11);
    TEST_ASSERT_EQUAL_size_t(0, lines.size());
    car.drive(2);
    TEST_ASSERT_EQUAL_size_t(1, lines.size());
    car.drive(30);
    TEST_ASSERT_EQUAL_size_t(1, lines.size());  // a parked car sends nothing
}

void test_a_faster_receiver_still_gives_one_point_a_second() {
    Car car;
    for (int i = 0; i < 50; ++i) {
        car.position();
        car.wait(200);
    }
    const std::string got = flags(car.finish());
    TEST_ASSERT_TRUE(got.size() >= 10 && got.size() <= 13);
    TEST_ASSERT_EQUAL_size_t(std::string::npos, got.find('0', 1));
}

void test_time_going_back_is_not_sent() {
    Car car;
    car.drive(2);
    car.fix.utc_ms -= 5000;
    car.drive(1);
    car.fix.utc_ms += 5000;
    car.drive(1);
    expect_flags("010", car);
}

void test_the_longest_batch_fits_one_message() {
    const std::string id(40, 'x');
    Car car(id.c_str(), 4294967295u);
    car.fix.lat = -89.123456;
    car.fix.lon = -179.123456;
    car.fix.speed_kmh = 500.0f;
    car.fix.heading_deg = -0.2f;  // printed as 359.8, never 360.0
    for (int i = 0; i < 10; ++i) {
        car.position();
        car.wait(1000);
    }
    TEST_ASSERT_EQUAL_size_t(1, lines.size());
    TEST_ASSERT_TRUE(lines[0].size() < 1100);
    TEST_ASSERT_NOT_EQUAL(std::string::npos, lines[0].find(",138.9,359.8,"));
    TEST_ASSERT_EQUAL_FLOAT(0.0f, heading_0_360(359.96f));
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_ten_seconds_of_driving_make_the_batch_the_backend_accepts);
    RUN_TEST(test_signature_covers_the_batch_and_is_not_valid_as_a_report);
    RUN_TEST(test_nothing_is_made_without_a_sink);
    RUN_TEST(test_detector_on_starts_with_the_second_point);
    RUN_TEST(test_detector_is_off_below_its_speed_limit);
    RUN_TEST(test_standing_still_is_not_sent_and_breaks_the_chain);
    RUN_TEST(test_lost_imu_samples_turn_the_next_point_off);
    RUN_TEST(test_missing_sensor_restart_or_calibration_means_off);
    RUN_TEST(test_a_missed_position_turns_the_next_point_off);
    RUN_TEST(test_poor_accuracy_is_off_and_a_useless_position_is_not_sent);
    RUN_TEST(test_a_batch_that_does_not_fill_is_sent_after_a_wait);
    RUN_TEST(test_a_faster_receiver_still_gives_one_point_a_second);
    RUN_TEST(test_time_going_back_is_not_sent);
    RUN_TEST(test_the_longest_batch_fits_one_message);
    return UNITY_END();
}
