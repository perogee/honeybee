// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

// Opcodes that only traces use (nectar_trace.cpp emits them, handlers/trace.inc runs them).
// X is applied to every name, in Opcode order.

// Conditions with a compare+branch handler of their own (VS/VC are too rare).
#define FI_CONDS(X, ...)                                                                           \
    X(Eq, __VA_ARGS__)                                                                             \
    X(Ne, __VA_ARGS__)                                                                             \
    X(Cs, __VA_ARGS__)                                                                             \
    X(Cc, __VA_ARGS__)                                                                             \
    X(Mi, __VA_ARGS__)                                                                             \
    X(Pl, __VA_ARGS__)                                                                             \
    X(Hi, __VA_ARGS__)                                                                             \
    X(Ls, __VA_ARGS__)                                                                             \
    X(Ge, __VA_ARGS__)                                                                             \
    X(Lt, __VA_ARGS__)                                                                             \
    X(Gt, __VA_ARGS__)                                                                             \
    X(Le, __VA_ARGS__)

// Operand 2 forms: immediate, plain register, register shifted by a non-zero immediate.
#define FI_ALU_FORMS(X, op) X(T##op##Imm) X(T##op##Reg) X(T##op##Lsl) X(T##op##Lsr) X(T##op##Asr)

// Addressing forms: register offset (added, LSL #n), post- and pre-indexed immediate.
#define FI_MEM_FORMS(X, op) X(T##op##Lsl) X(T##op##Post) X(T##op##Pre)

#define FI_CMPB_ONE(cond, X, kind) X(T##kind##B##cond) X(T##kind##B##cond##F)

#define FI_COND_ONE(cond, X, name) X(T##name##cond)

// Lengths of the register lists that functions save and restore
#define FI_LIST_LENGTHS(X, ...)                                                                    \
    X(1, __VA_ARGS__)                                                                              \
    X(2, __VA_ARGS__)                                                                              \
    X(3, __VA_ARGS__)                                                                              \
    X(4, __VA_ARGS__)                                                                              \
    X(5, __VA_ARGS__)                                                                              \
    X(6, __VA_ARGS__)                                                                              \
    X(7, __VA_ARGS__)                                                                              \
    X(8, __VA_ARGS__)                                                                              \
    X(9, __VA_ARGS__)
#define FI_LIST_ONE(length, X, name) X(T##name##length)

#define NECTAR_TRACE_OPCODES(X)                                                                \
    /* Control. Seam: a branch or block boundary inside the trace. */                              \
    X(TEnd)                                                                                        \
    X(TEndFast) X(TSeam) X(TSeamBl) X(TSeamBlx) X(TPcSync) X(TInvalid) X(TSwi) X(TMark) X(TStale)  \
        X(TCount) X(TRet) X(TCondB) X(TCondBEq) X(TCondBNe) X(TSkip) X(TSkipEq) X(TSkipNe)         \
            X(TDelayLoop) /* Ahead of routines that can run natively (nectar_routines.h) */        \
        X(TDivide) X(TFillRandom) /* Conditions where it's known what set the flags: a float       \
                                     compare (P) or a subtraction (S) */                           \
        X(TCondBP) X(TSkipP) FI_CONDS(FI_COND_ONE, X, CondBS)                                      \
            FI_CONDS(FI_COND_ONE, X, SkipS) /* ALU */                                              \
        FI_ALU_FORMS(X, Add) FI_ALU_FORMS(X, Sub) FI_ALU_FORMS(X, Rsb) FI_ALU_FORMS(X, And)        \
            FI_ALU_FORMS(X, Orr) FI_ALU_FORMS(X, Eor) FI_ALU_FORMS(X, Bic) FI_ALU_FORMS(X, Mov)    \
                X(TMvnImm) X(TMvnReg) X(TAddSImm) X(TAddSReg) X(TSubSImm) X(TSubSReg) X(TCmpImm)   \
                    X(TCmpReg) /* Single transfers */                                              \
        FI_MEM_FORMS(X, Ldr) FI_MEM_FORMS(X, LdrB) FI_MEM_FORMS(X, LdrH) FI_MEM_FORMS(X, LdrSB)    \
            FI_MEM_FORMS(X, LdrSH) FI_MEM_FORMS(X, Str) FI_MEM_FORMS(X, StrB)                      \
                FI_MEM_FORMS(X, StrH) X(TLdrSBImm) X(TLdrSHImm) /* Block transfers */              \
        X(TLdm) X(TLdmPc) X(TStm) X(TVldm)                                                         \
            X(TVstm) /* Runs of 2-4 transfers with the same base, sharing one page lookup */       \
        X(TLdrRun2) X(TLdrRun3) X(TLdrRun4) X(TStrRun2) X(TStrRun3) X(TStrRun4) X(TVldrRun2)       \
            X(TVldrRun3) X(TVldrRun4) X(TVstrRun2) X(TVstrRun3)                                    \
                X(TVstrRun4) /* Compare/subtract + branch, per condition; the F forms also keep    \
                                the flags */                                                       \
        FI_CONDS(FI_CMPB_ONE, X, CmpImm) FI_CONDS(FI_CMPB_ONE, X, CmpReg)                          \
            FI_CONDS(FI_CMPB_ONE, X, SubsImm) FI_CONDS(FI_CMPB_ONE, X, SubsReg) X(TTstImmBEq)      \
                X(TTstImmBNe) X(TTstRegBEq) X(TTstRegBNe) /* Guarded traces: the time is checked   \
                                                             once, ahead of everything else */     \
        X(TGuard) X(TCallX) X(TWhen) X(TWhenEq) X(TWhenNe) X(TWhenP)                               \
            FI_CONDS(FI_COND_ONE, X, WhenS) /* Registers that follow each other, and LR or PC,     \
                                               on the stack */                                     \
        FI_LIST_LENGTHS(FI_LIST_ONE, X, Push) FI_LIST_LENGTHS(FI_LIST_ONE, X, PopPc)               \
            FI_LIST_LENGTHS(FI_LIST_ONE, X, PopLr) /* and anywhere */                              \
        X(TLdmRow2) X(TLdmRow3) X(TLdmRow4) X(TStmRow2) X(TStmRow3) X(TStmRow4)
