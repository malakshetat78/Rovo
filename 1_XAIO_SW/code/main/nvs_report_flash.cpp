#include "nvs_report_flash.h"

#include <cstdio>

#include "nvs_flash.h"

namespace {
constexpr char kPartition[] = "reports";

struct Key {
    char s[8];
    explicit Key(size_t slot) { std::snprintf(s, sizeof s, "r%03u", static_cast<unsigned>(slot % 1000)); }
};
}  // namespace

bool NvsReportFlash::begin()
{
    esp_err_t err = nvs_flash_init_partition(kPartition);
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        // Old data from another firmware. Only this partition is erased, never "nvs" with the device key.
        std::printf("ECU WARN report partition not usable (%s): erasing it\n", esp_err_to_name(err));
        err = nvs_flash_erase_partition(kPartition);
        if (err == ESP_OK) err = nvs_flash_init_partition(kPartition);
    }
    if (err == ESP_OK) err = nvs_open_from_partition(kPartition, "pending", NVS_READWRITE, &handle_);
    if (err != ESP_OK) std::printf("ECU WARN report partition: %s\n", esp_err_to_name(err));
    return err == ESP_OK;
}

icvsp::ReportFlash::Read NvsReportFlash::read(size_t slot, uint8_t* buf, size_t cap, size_t& len)
{
    len = cap;
    const esp_err_t err = nvs_get_blob(handle_, Key(slot).s, buf, &len);
    if (err == ESP_ERR_NVS_NOT_FOUND) return Read::Empty;
    return err == ESP_OK ? Read::Ok : Read::Failed;
}

bool NvsReportFlash::write(size_t slot, const uint8_t* buf, size_t len)
{
    return nvs_set_blob(handle_, Key(slot).s, buf, len) == ESP_OK && nvs_commit(handle_) == ESP_OK;
}

bool NvsReportFlash::erase(size_t slot)
{
    const esp_err_t err = nvs_erase_key(handle_, Key(slot).s);
    return err == ESP_ERR_NVS_NOT_FOUND || (err == ESP_OK && nvs_commit(handle_) == ESP_OK);
}
