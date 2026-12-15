// Copyright 2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Handlers of the opcodes both dispatch loops run, in Opcode order.

        HANDLER(Invalid),
        HANDLER(Nop),
        HANDLER(EndBlock),

        // Data Processing - ALU (no flags)
        HANDLER(And),
        HANDLER(Eor),
        HANDLER(Sub),
        HANDLER(Rsb),
        HANDLER(Add),
        HANDLER(Adc),
        HANDLER(Sbc),
        HANDLER(Rsc),
        HANDLER(Tst),
        HANDLER(Teq),
        HANDLER(Cmp),
        HANDLER(Cmn),
        HANDLER(Orr),
        HANDLER(Mov),
        HANDLER(Bic),
        HANDLER(Mvn),

        // Data Processing - ALU (with flags)
        HANDLER(AndS),
        HANDLER(EorS),
        HANDLER(SubS),
        HANDLER(RsbS),
        HANDLER(AddS),
        HANDLER(AdcS),
        HANDLER(SbcS),
        HANDLER(RscS),
        HANDLER(OrrS),
        HANDLER(MovS),
        HANDLER(BicS),
        HANDLER(MvnS),

        // Multiply
        HANDLER(Mul),
        HANDLER(MulS),
        HANDLER(Mla),
        HANDLER(MlaS),
        HANDLER(Umull),
        HANDLER(UmullS),
        HANDLER(Umlal),
        HANDLER(UmlalS),
        HANDLER(Smull),
        HANDLER(SmullS),
        HANDLER(Smlal),
        HANDLER(SmlalS),

        // Load/Store
        HANDLER(Ldr),
        HANDLER(LdrB),
        HANDLER(LdrH),
        HANDLER(LdrSB),
        HANDLER(LdrSH),
        HANDLER(Str),
        HANDLER(StrB),
        HANDLER(StrH),

        // Load/Store Multiple
        HANDLER(Ldm),
        HANDLER(Stm),

        // Branch
        HANDLER(B),
        HANDLER(Bl),
        HANDLER(Bx),
        HANDLER(Blx),

        // Miscellaneous
        HANDLER(Clz),
        HANDLER(Swi),
        HANDLER(Mrs),
        HANDLER(Msr),

        // Extension
        HANDLER(Sxtb),
        HANDLER(Sxth),
        HANDLER(Uxtb),
        HANDLER(Uxth),

        // Byte reversal
        HANDLER(Rev),
        HANDLER(Rev16),
        HANDLER(Revsh),

        // Saturating arithmetic
        HANDLER(Qadd),
        HANDLER(Qsub),
        HANDLER(Qdadd),
        HANDLER(Qdsub),
        HANDLER(Ssat),
        HANDLER(Usat),

        // Parallel add/sub
        HANDLER(Sadd16),
        HANDLER(Ssub16),
        HANDLER(Sadd8),
        HANDLER(Ssub8),
        HANDLER(Uadd16),
        HANDLER(Usub16),
        HANDLER(Uadd8),
        HANDLER(Usub8),

        // Unsigned saturating parallel
        HANDLER(Uqadd16),
        HANDLER(Uqsub16),
        HANDLER(Uqadd8),
        HANDLER(Uqsub8),

        // Signed saturating parallel
        HANDLER(Qadd16),
        HANDLER(Qsub16),
        HANDLER(Qadd8),
        HANDLER(Qsub8),

        // Signed halving parallel
        HANDLER(Shadd16),
        HANDLER(Shsub16),
        HANDLER(Shadd8),
        HANDLER(Shsub8),

        // Unsigned halving parallel
        HANDLER(Uhadd16),
        HANDLER(Uhsub16),
        HANDLER(Uhadd8),
        HANDLER(Uhsub8),

        // Extend with Add
        HANDLER(Sxtab),
        HANDLER(Sxtab16),
        HANDLER(Sxtah),
        HANDLER(Uxtab),
        HANDLER(Uxtab16),
        HANDLER(Uxtah),

        // Bit field
        HANDLER(Bfc),
        HANDLER(Bfi),
        HANDLER(Sbfx),
        HANDLER(Ubfx),

        // Bit reversal
        HANDLER(Rbit),

        // Move top halfword
        HANDLER(Movt),

        // SIMD/Packed
        HANDLER(Pkhbt),
        HANDLER(Pkhtb),
        HANDLER(Sel),
        HANDLER(Usad8),
        HANDLER(Usada8),

        // VFP Register Transfer
        HANDLER(VmovArmToS),
        HANDLER(VmovSToArm),
        HANDLER(VmovArmToD),
        HANDLER(VmovDToArm),
        HANDLER(Vmrs),
        HANDLER(Vmsr),

        // VFP Data Processing (single precision)
        HANDLER(VaddS),
        HANDLER(VsubS),
        HANDLER(VmulS),
        HANDLER(VdivS),
        HANDLER(VmlaS),
        HANDLER(VmlsS),
        HANDLER(VnmlaS),
        HANDLER(VnmlsS),
        HANDLER(VnmulS),
        HANDLER(VabsS),
        HANDLER(VnegS),
        HANDLER(VsqrtS),
        HANDLER(VmovS),
        HANDLER(VmovImmS),

        // VFP Data Processing (double precision)
        HANDLER(VaddD),
        HANDLER(VsubD),
        HANDLER(VmulD),
        HANDLER(VdivD),
        HANDLER(VmlaD),
        HANDLER(VmlsD),
        HANDLER(VnmlaD),
        HANDLER(VnmlsD),
        HANDLER(VnmulD),
        HANDLER(VabsD),
        HANDLER(VnegD),
        HANDLER(VsqrtD),
        HANDLER(VmovD),
        HANDLER(VmovImmD),

        // VFP Comparison
        HANDLER(VcmpS),
        HANDLER(VcmpD),
        HANDLER(VcmpzS),
        HANDLER(VcmpzD),

        // VFP Conversion
        HANDLER(VcvtSToInt),
        HANDLER(VcvtIntToS),
        HANDLER(VcvtDToS),
        HANDLER(VcvtSToD),
        HANDLER(VcvtDToInt),
        HANDLER(VcvtIntToD),

        // VFP Load/Store
        HANDLER(VldrS),
        HANDLER(VstrS),
        HANDLER(VldrD),
        HANDLER(VstrD),

        // VFP Load/Store Multiple
        HANDLER(VldmS),
        HANDLER(VstmS),
        HANDLER(VldmD),
        HANDLER(VstmD),

        // Native Thumb16 handlers
        HANDLER(ThumbLslImm),
        HANDLER(ThumbLsrImm),
        HANDLER(ThumbAsrImm),
        HANDLER(ThumbAddReg3),
        HANDLER(ThumbSubReg3),
        HANDLER(ThumbAddImm3),
        HANDLER(ThumbSubImm3),
        HANDLER(ThumbMovImm8),
        HANDLER(ThumbCmpImm8),
        HANDLER(ThumbAddImm8),
        HANDLER(ThumbSubImm8),
        HANDLER(ThumbAnd),
        HANDLER(ThumbEor),
        HANDLER(ThumbLslReg),
        HANDLER(ThumbLsrReg),
        HANDLER(ThumbAsrReg),
        HANDLER(ThumbAdc),
        HANDLER(ThumbSbc),
        HANDLER(ThumbRor),
        HANDLER(ThumbTst),
        HANDLER(ThumbNeg),
        HANDLER(ThumbCmpReg),
        HANDLER(ThumbCmn),
        HANDLER(ThumbOrr),
        HANDLER(ThumbMul),
        HANDLER(ThumbBic),
        HANDLER(ThumbMvn),
        HANDLER(ThumbAddHi),
        HANDLER(ThumbCmpHi),
        HANDLER(ThumbMovHi),
        HANDLER(ThumbBx),
        HANDLER(ThumbBlxReg),
        HANDLER(ThumbLdrReg),
        HANDLER(ThumbStrReg),
        HANDLER(ThumbLdrImm5),
        HANDLER(ThumbStrImm5),
        HANDLER(ThumbLdrbReg),
        HANDLER(ThumbStrbReg),
        HANDLER(ThumbLdrbImm5),
        HANDLER(ThumbStrbImm5),
        HANDLER(ThumbLdrhReg),
        HANDLER(ThumbStrhReg),
        HANDLER(ThumbLdrhImm5),
        HANDLER(ThumbStrhImm5),
        HANDLER(ThumbLdrsb),
        HANDLER(ThumbLdrsh),
        HANDLER(ThumbLdrSp),
        HANDLER(ThumbStrSp),
        HANDLER(ThumbLdrPc),
        HANDLER(ThumbAddPcImm),
        HANDLER(ThumbAddSpImm),
        HANDLER(ThumbAddSpImm7),
        HANDLER(ThumbSubSpImm7),
        HANDLER(ThumbPush),
        HANDLER(ThumbPop),
        HANDLER(ThumbLdmia),
        HANDLER(ThumbStmia),
        HANDLER(ThumbBCond),
        HANDLER(ThumbB),
        HANDLER(ThumbSwi),
        HANDLER(ThumbSxth),
        HANDLER(ThumbSxtb),
        HANDLER(ThumbUxth),
        HANDLER(ThumbUxtb),
        HANDLER(ThumbRev),
        HANDLER(ThumbRev16),
        HANDLER(ThumbRevsh),

        // Thumb32 handlers
        HANDLER(ThumbBl),
        HANDLER(ThumbBlxImm),

        // Fused instruction handlers
        HANDLER(FusedSubsBcc),
        HANDLER(FusedSubsRegBcc),
        HANDLER(FusedCmpBcc),
        HANDLER(FusedCmpRegBcc),
        HANDLER(FusedTstBcc),
        HANDLER(FusedTstRegBcc),
        HANDLER(FusedTeqBcc),
        HANDLER(FusedTeqRegBcc),
        HANDLER(ThumbFusedSubsBcc),
        HANDLER(ThumbFusedCmpBcc),
        HANDLER(ThumbFusedCmpRegBcc),
        HANDLER(ThumbFusedTstBcc),
        HANDLER(FusedAddCmpBcc),
        // Unrolled loop handlers (hot block optimization)
        HANDLER(ThumbUnrolledSubsLoop),
        HANDLER(ArmUnrolledSubsLoop),
        HANDLER(ThumbUnrolledCmpLoop),
        // Coprocessor (CP15)
        HANDLER(Mrc),
        HANDLER(Mcr),
        // Exclusive load/store
        HANDLER(Ldrex),
        HANDLER(Strex),
        HANDLER(Ldrexb),
        HANDLER(Strexb),
        HANDLER(Ldrexh),
        HANDLER(Strexh),
        HANDLER(Ldrexd),
        HANDLER(Strexd),
        HANDLER(Clrex),
        // Doubleword load/store
        HANDLER(Ldrd),
        HANDLER(Strd),
        // Halfword multiplies
        HANDLER(Smulxy),
        HANDLER(Smlaxy),
        HANDLER(Smulwy),
        HANDLER(Smlawy),
        HANDLER(Smlalxy),
        // Decode-time specialized opcodes
        HANDLER(LdrImm),
        HANDLER(StrImm),
        HANDLER(LdrBImm),
        HANDLER(StrBImm),
        HANDLER(LdrHImm),
        HANDLER(StrHImm),
        HANDLER(BlxImm),
        // PC-source elimination
        HANDLER(LdrLit),
        HANDLER(PcSetup),
