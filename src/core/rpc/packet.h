// Copyright 2018-2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstddef>
#include <functional>
#include <span>
#include "common/common_types.h"

namespace Core::RPC {

enum class PacketType : u32 {
    Undefined = 0,
    ReadMemory = 1,
    WriteMemory = 2,
    ProcessList = 3,
    SetGetProcess = 4,

    // Automation commands. Unless noted otherwise, replies start with a u32 result code
    // (see ResultCode) followed by UTF-8 text made of "key=value" lines.
    GetStatus = 0x10,    ///< No arguments.
    GetPerfStats = 0x11, ///< No arguments.
    SetPadState = 0x12,  ///< InputRequest (hold/release/unit ignored). Persistent until changed.
    PressButtons = 0x13, ///< InputRequest. Queued timed press.
    Screenshot = 0x14,   ///< u32 resolution scale (0 = current), u32 flags, UTF-8 path.
    SaveState = 0x15,    ///< u32 slot, u32 flags, optional UTF-8 path.
    LoadState = 0x16,    ///< u32 slot, u32 flags, optional UTF-8 path. Replies before loading.
    Pause = 0x17,        ///< No arguments.
    Resume = 0x18,       ///< No arguments.
    FrameAdvance = 0x19, ///< u32 frame count.
    Quit = 0x1A,         ///< No arguments. Replies, then asks the frontend to exit.
};

enum class ResultCode : u32 {
    Success = 0,
    InvalidArgument = 1,
    NotRunning = 2,
    Busy = 3,
    Timeout = 4,
    Failed = 5,
};

/// Flags for InputRequest::flags
enum InputRequestFlags : u32 {
    InputFlagCirclePad = 1 << 0,  ///< circle_x/circle_y are valid
    InputFlagCStick = 1 << 1,     ///< cstick_x/cstick_y are valid
    InputFlagTouch = 1 << 2,      ///< touch_x/touch_y are valid
    InputFlagClearQueue = 1 << 3, ///< SetPadState: also drop all queued timed presses
};

/// Units for InputRequest::unit
enum class InputTimeUnit : u32 {
    Frames = 0,       ///< Emulated frames (~59.83 Hz)
    Milliseconds = 1, ///< Emulated milliseconds
};

struct PacketHeader {
    u32 version;
    u32 id;
    PacketType packet_type;
    u32 packet_size;
};

#pragma pack(push, 1)
struct ProcessInfo {
    u32 process_id;
    u64 title_id;
    std::array<u8, 8> process_name;
};
static_assert(sizeof(ProcessInfo) == 0x14, "Incorrect ProcessInfo size");

/// Payload of SetPadState and PressButtons requests.
struct InputRequest {
    u32 buttons; ///< HID PadState bit layout (A = bit 0 ... Y = bit 11), ZL = bit 14, ZR = bit 15
    u32 flags;   ///< InputRequestFlags
    float circle_x;
    float circle_y;
    float cstick_x;
    float cstick_y;
    u16 touch_x; ///< Bottom screen pixel, 0-319
    u16 touch_y; ///< Bottom screen pixel, 0-239
    u32 hold;    ///< PressButtons: how long to hold the input
    u32 release; ///< PressButtons: release gap after the hold, before the next queued press
    u32 unit;    ///< PressButtons: InputTimeUnit for hold and release
};
static_assert(sizeof(InputRequest) == 40, "Incorrect InputRequest size");
/// SetPadState requests may omit the trailing hold/release/unit fields.
constexpr u32 MIN_SET_PAD_STATE_SIZE = offsetof(InputRequest, hold);
#pragma pack(pop)

constexpr u32 CURRENT_VERSION = 1;
constexpr u32 MIN_PACKET_SIZE = sizeof(PacketHeader);
constexpr u32 MAX_PACKET_DATA_SIZE = 1024;
constexpr u32 MAX_PACKET_SIZE = MIN_PACKET_SIZE + MAX_PACKET_DATA_SIZE;
constexpr u32 MAX_READ_SIZE = MAX_PACKET_DATA_SIZE;
constexpr u32 MAX_PROCESSES_IN_LIST = (MAX_PACKET_DATA_SIZE - sizeof(u32)) / sizeof(ProcessInfo);

class Packet {
public:
    explicit Packet(const PacketHeader& header, u8* data,
                    std::function<void(Packet&)> send_reply_callback);
    ~Packet();

    u32 GetVersion() const {
        return header.version;
    }

    u32 GetId() const {
        return header.id;
    }

    PacketType GetPacketType() const {
        return header.packet_type;
    }

    u32 GetPacketDataSize() const {
        return header.packet_size;
    }

    const PacketHeader& GetHeader() const {
        return header;
    }

    std::span<u8, MAX_PACKET_DATA_SIZE> GetPacketData() {
        return packet_data;
    }

    void SetPacketDataSize(u32 size) {
        header.packet_size = size;
    }

    void SendReply() {
        send_reply_callback(*this);
    }

private:
    struct PacketHeader header;
    std::array<u8, MAX_PACKET_DATA_SIZE> packet_data;

    std::function<void(Packet&)> send_reply_callback;
};

} // namespace Core::RPC
