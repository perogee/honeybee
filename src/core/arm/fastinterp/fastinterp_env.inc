// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Operand and memory helpers shared by the two dispatch loops (ExecuteBlock and ExecuteTrace).
// Included inside the function body, where `this` and `inst` are in scope.

    // Helper to compute shifted operand 2 (with carry computation for flag-setting ops)
    auto GetOp2 = [this, &inst](bool& carry) -> u32 {
        if (inst->dp.rm == 0xFF) {
            // Immediate: flags bit 0 = carry-out is imm bit 31,
            // bit 1 = complemented (ORN stores the inverted immediate)
            if (inst->dp.flags & 1) {
                carry = ((inst->dp.imm >> 31) ^ (inst->dp.flags >> 1)) & 1;
            }
            return inst->dp.imm;
        }
        u32 rm_val = state_.regs[inst->dp.rm];
        if (inst->dp.rs != 0xFF) {
            // Register-specified shift amount
            u8 shift_amt = state_.regs[inst->dp.rs] & 0xFF;
            return ShiftReg(rm_val, inst->dp.shift_type, shift_amt, carry);
        } else {
            // Immediate shift amount
            return ShiftImm(rm_val, inst->dp.shift_type, inst->dp.shift_imm, carry);
        }
    };

    // Fast helper for non-flag-setting operations (skips carry computation)
    auto GetOp2Fast = [this, &inst]() -> u32 {
        if (inst->dp.rm == 0xFF) {
            return inst->dp.imm;
        }
        u32 rm_val = state_.regs[inst->dp.rm];
        // Fast path: no shift (LSL #0)
        if (inst->dp.rs == 0xFF && inst->dp.shift_imm == 0 &&
            inst->dp.shift_type == ShiftType::LSL) {
            return rm_val;
        }
        if (inst->dp.rs != 0xFF) {
            u8 shift_amt = state_.regs[inst->dp.rs] & 0xFF;
            if (shift_amt == 0)
                return rm_val;
            return ShiftNoCarry(rm_val, inst->dp.shift_type, shift_amt);
        } else {
            return ShiftNoCarry(rm_val, inst->dp.shift_type, inst->dp.shift_imm);
        }
    };

    // ========================================================================
    // Memory Access Macros
    // ========================================================================
    // Macros rather than lambdas: capturing 'this' costs a closure in tight
    // loops like LDM/STM.

    u8** const local_page_ptrs = state_.page_pointers;

// Fast-path read macros with direct page table access
#define MEM_READ8(addr, result)                                                                    \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];              \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            (result) = access_page[access_addr & FASTINTERP_PAGE_MASK];                            \
        } else {                                                                                   \
            (result) = memory_.Read8(access_addr);                                                 \
        }                                                                                          \
    } while (0)

#define MEM_READ16(addr, result)                                                                   \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];              \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            std::memcpy(&(result), &access_page[access_addr & FASTINTERP_PAGE_MASK], 2);           \
        } else {                                                                                   \
            (result) = memory_.Read16(access_addr);                                                \
        }                                                                                          \
    } while (0)

#define MEM_READ32(addr, result)                                                                   \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];              \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            std::memcpy(&(result), &access_page[access_addr & FASTINTERP_PAGE_MASK], 4);           \
        } else {                                                                                   \
            (result) = memory_.Read32(access_addr);                                                \
        }                                                                                          \
    } while (0)

// Fast-path write macros with direct page table access
#define MEM_WRITE8(addr, value)                                                                    \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u8 access_value = (value);                                                           \
        u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];                    \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            access_page[access_addr & FASTINTERP_PAGE_MASK] = access_value;                        \
        } else {                                                                                   \
            memory_.Write8(access_addr, access_value);                                             \
        }                                                                                          \
    } while (0)

#define MEM_WRITE16(addr, value)                                                                   \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u16 access_value = (value);                                                          \
        u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];                    \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            std::memcpy(&access_page[access_addr & FASTINTERP_PAGE_MASK], &access_value, 2);       \
        } else {                                                                                   \
            memory_.Write16(access_addr, access_value);                                            \
        }                                                                                          \
    } while (0)

#define MEM_WRITE32(addr, value)                                                                   \
    do {                                                                                           \
        const u32 access_addr = (addr);                                                            \
        const u32 access_value = (value);                                                          \
        u8* access_page = local_page_ptrs[access_addr >> FASTINTERP_PAGE_BITS];                    \
        if (__builtin_expect(access_page != nullptr, 1)) {                                         \
            std::memcpy(&access_page[access_addr & FASTINTERP_PAGE_MASK], &access_value, 4);       \
        } else {                                                                                   \
            memory_.Write32(access_addr, access_value);                                            \
        }                                                                                          \
    } while (0)

    // Expression-form counterparts of the statement-form MEM_* macros, used
    // inline by the load/store, VFP, and Thumb handlers.
    auto MemRead8 = [this, local_page_ptrs](u32 addr) -> u8 {
        const u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            return page[addr & FASTINTERP_PAGE_MASK];
        }
        return memory_.Read8(addr);
    };

    auto MemRead16 = [this, local_page_ptrs](u32 addr) -> u16 {
        const u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            u16 value;
            std::memcpy(&value, &page[addr & FASTINTERP_PAGE_MASK], 2);
            return value;
        }
        return memory_.Read16(addr);
    };

    auto MemRead32 = [this, local_page_ptrs](u32 addr) -> u32 {
        const u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            u32 value;
            std::memcpy(&value, &page[addr & FASTINTERP_PAGE_MASK], 4);
            return value;
        }
        return memory_.Read32(addr);
    };

    auto MemWrite8 = [this, local_page_ptrs](u32 addr, u8 value) {
        u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            page[addr & FASTINTERP_PAGE_MASK] = value;
            return;
        }
        memory_.Write8(addr, value);
    };

    auto MemWrite16 = [this, local_page_ptrs](u32 addr, u16 value) {
        u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            std::memcpy(&page[addr & FASTINTERP_PAGE_MASK], &value, 2);
            return;
        }
        memory_.Write16(addr, value);
    };

    auto MemWrite32 = [this, local_page_ptrs](u32 addr, u32 value) {
        u8* page = local_page_ptrs[addr >> FASTINTERP_PAGE_BITS];
        if (__builtin_expect(page != nullptr, 1)) {
            std::memcpy(&page[addr & FASTINTERP_PAGE_MASK], &value, 4);
            return;
        }
        memory_.Write32(addr, value);
    };
