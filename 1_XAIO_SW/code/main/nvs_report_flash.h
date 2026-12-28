#pragma once
// icvsp::ReportFlash on its own NVS partition ("reports", see partitions.csv), so a problem here can never touch the
// device key. NVS writes a new record before it deletes the old one, and checks every record with a CRC.
// Reports hold positions and are not encrypted in flash (needs flash encryption, not done yet).
#include "nvs.h"
#include "report_store.h"

class NvsReportFlash : public icvsp::ReportFlash {
public:
    // False if the partition is missing or cannot be used: the store then has to work from RAM only.
    bool begin();
    Read read(size_t slot, uint8_t* buf, size_t cap, size_t& len) override;
    bool write(size_t slot, const uint8_t* buf, size_t len) override;
    bool erase(size_t slot) override;

private:
    nvs_handle_t handle_ = 0;
};
