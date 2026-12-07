/** @file
  Program MSR_TURBO_RATIO_LIMIT (0x1AD) on every logical CPU before the OS starts.
  Optionally also MSR_POWER_CTL (0x1FC: eet=0, c1e=0), IA32_ENERGY_PERF_BIAS
  (0x1B0: epb=1..15) and MSR_RING_RATIO_LIMIT (0x620: ring=<n>|pin|max).

  Every MSR access runs under a temporary #GP handler, so a CPU or firmware that
  rejects the access is reported instead of hanging the boot. The result is
  published in a volatile variable, TurboRatioLimitStatus. The driver always
  returns EFI_SUCCESS.

  Copyright (c) 2026, d3vl0pr. All rights reserved.<BR>
  SPDX-License-Identifier: BSD-3-Clause
**/

#include <Uefi.h>
#include <Library/BaseLib.h>
#include <Library/BaseMemoryLib.h>
#include <Library/DebugLib.h>
#include <Library/OcBootManagementLib.h>
#include <Library/OcFlexArrayLib.h>
#include <Library/PrintLib.h>
#include <Library/SynchronizationLib.h>
#include <Library/UefiBootServicesTableLib.h>
#include <Library/UefiRuntimeServicesTableLib.h>
#include <Protocol/Cpu.h>
#include <Protocol/LoadedImage.h>
#include <Protocol/MpService.h>
#include <Register/Intel/Cpuid.h>

#include "TurboRatioTable.h"

#define TRL_MSR_PLATFORM_INFO      0xCE
#define TRL_MSR_FLEX_RATIO         0x194
#define TRL_MSR_TURBO_RATIO_LIMIT  0x1AD
#define TRL_MSR_POWER_CTL          0x1FC
#define TRL_MSR_RING_RATIO_LIMIT   0x620
//
// Current ring ratio in bits 6:0. Not in the SDM; Linux uncore-frequency reads it
// (MSR_UNCORE_PERF_STATUS). Read for the status only, under the #GP guard.
//
#define TRL_MSR_UNCORE_PERF_STATUS  0x621

//
// MSR_POWER_CTL (0x1FC). Intel SDM Vol. 4, 6th gen+ Core MSR table, as copied in
// MdePkg Register/Intel/Msr/SkylakeMsr.h (MSR_SKYLAKE_POWER_CTL_REGISTER):
//   bit 1  C1E Enable (R/W, package scope).
//   bit 19 the SDM table calls it "Disable Race to Halt Optimization" and puts
//          "Disable Energy Efficiency Optimization" at bit 20. Linux uses bit 19
//          (msr-index.h MSR_IA32_POWER_CTL_BIT_EE = 19; intel_pstate sets it on model
//          0x9E, INTEL_KABYLAKE), and on this NUC9 Linux logged "Disabling energy
//          efficiency optimization" with 0x1FC then reading 0x2C005D (bit 19 set).
// The SDM lists no lock bit covering bits 1 or 19; the read-back is the check.
// The register is listed as core scope, so every core is written.
//
#define TRL_POWER_CTL_C1E          BIT1
#define TRL_POWER_CTL_EE_DISABLE   BIT19

//
// IA32_ENERGY_PERF_BIAS (0x1B0), architectural, per thread: bits 3:0, 0 = performance,
// 15 = energy saving; present when CPUID.06H:ECX[3]. Intel SDM Vol. 3B 14.3.4;
// MdePkg ArchitecturalMsr.h MSR_IA32_ENERGY_PERF_BIAS. No lock bit.
// 0 is refused: XCPM treats EPB 0 as invalid.
//
#define TRL_MSR_ENERGY_PERF_BIAS  0x1B0
#define TRL_EPB_MASK              0xFULL
#define TRL_CPUID6_ECX_EPB        BIT3

//
// Upper bound for the AP pass; each AP does two MSR accesses.
//
#define TRL_AP_TIMEOUT_US  1000000

#define TRL_STATUS_NAME  L"TurboRatioLimitStatus"

typedef enum {
  TrlRingNone,
  TrlRingRatio,   // ring=<n>: set max ring ratio
  TrlRingPin,     // ring=pin: min ring ratio = max ring ratio
  TrlRingMax      // ring=max: report only, no readable fused max to raise to
} TRL_RING_MODE;

//
// Parsed driver arguments. A NULL *Skip with the feature requested means apply it.
//
typedef struct {
  UINT8            Ratios[TRL_GROUPS];
  BOOLEAN          Explicit;       // Ratios came from ratios=
  CONST CHAR8      *TrlSkip;
  BOOLEAN          Eet;            // eet=0
  BOOLEAN          C1e;            // c1e=0
  CONST CHAR8      *PowerCtlSkip;
  TRL_RING_MODE    RingMode;
  UINT8            Ring;
  CONST CHAR8      *RingSkip;
  UINT8            Epb;            // epb=<1..15>, 0 when absent
  CONST CHAR8      *EpbSkip;
} TRL_OPTIONS;

//
// How far above the current 1-core ratio an explicit ratios= table may go.
// The built-in default may not exceed it at all, so it cannot overclock another CPU.
//
#define TRL_MAX_ABOVE_CURRENT  4

//
// 35979BBE-25D7-4ECE-A94E-F6F889DB6534
//
STATIC EFI_GUID  mTrlStatusGuid = {
  0x35979BBE, 0x25D7, 0x4ECE, { 0xA9, 0x4E, 0xF6, 0xF8, 0x89, 0xDB, 0x65, 0x34 }
};

STATIC CONST UINT8  mTrlDefaultRatios[TRL_GROUPS] = { 50, 50, 50, 50, 46, 45, 44, 42 };

//
// MSR accesses skipped by TrlGpHandler, on any CPU.
//
STATIC volatile UINT32  mTrlFaults;

//
// AP pass: each AP sets Msr = (Msr & ~mTrlMask) | mTrlBits; mTrlApOk counts read-backs that match.
// mTrlApBroken stops later passes after a failed one, so a straggling AP never sees new globals.
//
STATIC volatile UINT32  mTrlApOk;
STATIC UINT32           mTrlMsr;
STATIC UINT64           mTrlMask;
STATIC UINT64           mTrlBits;
STATIC BOOLEAN          mTrlApBroken;

//
// This image's bounds: only RDMSR/WRMSR faults inside it are skipped.
//
STATIC UINTN  mTrlImageStart;
STATIC UINTN  mTrlImageEnd;

/**
  Temporary #GP handler: skip a faulting RDMSR or WRMSR and count it.
  A faulting RDMSR returns 0. Runs on the BSP and, through the shared IDT, on APs,
  so it must not call any UEFI service.
**/
STATIC
VOID
EFIAPI
TrlGpHandler (
  IN EFI_EXCEPTION_TYPE  ExceptionType,
  IN EFI_SYSTEM_CONTEXT  SystemContext
  )
{
 #if defined (MDE_CPU_X64)
  EFI_SYSTEM_CONTEXT_X64  *Context;
  UINT8                   *Ip;

  Context = SystemContext.SystemContextX64;
  Ip      = (UINT8 *)(UINTN)Context->Rip;
 #else
  EFI_SYSTEM_CONTEXT_IA32  *Context;
  UINT8                    *Ip;

  Context = SystemContext.SystemContextIa32;
  Ip      = (UINT8 *)(UINTN)Context->Eip;
 #endif

  //
  // Not our RDMSR (0F 32) or WRMSR (0F 30): nothing safe to skip, stop like the default handler.
  // The bounds check comes first so a wild IP is never dereferenced.
  //
  if (  ((UINTN)Ip < mTrlImageStart)
     || ((UINTN)Ip + 2 > mTrlImageEnd)
     || (Ip[0] != 0x0F)
     || ((Ip[1] != 0x30) && (Ip[1] != 0x32)))
  {
    CpuDeadLoop ();
  }

 #if defined (MDE_CPU_X64)
  if (Ip[1] == 0x32) {
    Context->Rax = 0;
    Context->Rdx = 0;
  }

  Context->Rip += 2;
 #else
  if (Ip[1] == 0x32) {
    Context->Eax = 0;
    Context->Edx = 0;
  }

  Context->Eip += 2;
 #endif

  InterlockedIncrement (&mTrlFaults);
}

STATIC
BOOLEAN
TrlReadMsr (
  IN  UINT32  Index,
  OUT UINT64  *Value
  )
{
  UINT32  Faults;

  Faults = mTrlFaults;
  MemoryFence ();
  *Value = AsmReadMsr64 (Index);
  MemoryFence ();
  return Faults == mTrlFaults;
}

STATIC
BOOLEAN
TrlWriteMsr (
  IN UINT32  Index,
  IN UINT64  Value
  )
{
  UINT32  Faults;

  Faults = mTrlFaults;
  MemoryFence ();
  AsmWriteMsr64 (Index, Value);
  MemoryFence ();
  return Faults == mTrlFaults;
}

/**
  AP procedure: read-modify-write this CPU's own copy of the MSR and count a
  correct, fault-free read-back, so thread-, core- and package-scoped MSRs all
  keep their other bits. APs run one at a time, so the mTrlFaults check in
  TrlReadMsr/TrlWriteMsr sees only this AP's faults.
**/
STATIC
VOID
EFIAPI
TrlApProcedure (
  IN OUT VOID  *Buffer
  )
{
  UINT32  Msr;
  UINT64  Value;
  UINT64  New;

  Msr = mTrlMsr;
  if (!TrlReadMsr (Msr, &Value)) {
    return;
  }

  New = (Value & ~mTrlMask) | mTrlBits;
  if (TrlWriteMsr (Msr, New) && TrlReadMsr (Msr, &Value) && (Value == New)) {
    InterlockedIncrement (&mTrlApOk);
  }
}

/**
  Append "; " (unless Out is empty) and a formatted string to Out. Truncates.
**/
STATIC
VOID
EFIAPI
TrlAppend (
  IN OUT CHAR8        *Out,
  IN     UINTN        OutSize,
  IN     CONST CHAR8  *Format,
  ...
  )
{
  VA_LIST  Marker;
  UINTN    Len;

  Len = AsciiStrLen (Out);
  if (Len != 0) {
    Len += AsciiSPrint (Out + Len, OutSize - Len, "; ");
  }

  VA_START (Marker, Format);
  AsciiVSPrint (Out + Len, OutSize - Len, Format, Marker);
  VA_END (Marker);
}

/**
  Set Msr = (OldValue & ~Mask) | Bits on the BSP and read it back. If it stuck,
  do the same read-modify-write on every other enabled CPU; if not, put OldValue
  back. Appends
  "<Label>=<Done|partial>(0x<Msr> 0x<old>-><new> cpus=N/M)" or
  "<Label>=skipped: <reason>" to Out. Call with TrlGpHandler installed.
**/
STATIC
VOID
TrlWriteAll (
  IN     UINT32       Msr,
  IN     UINT64       OldValue,
  IN     UINT64       Mask,
  IN     UINT64       Bits,
  IN     CONST CHAR8  *Label,
  IN     CONST CHAR8  *DoneWord,
  IN OUT CHAR8        *Out,
  IN     UINTN        OutSize
  )
{
  EFI_STATUS                Status;
  EFI_MP_SERVICES_PROTOCOL  *Mp;
  UINT64                    Readback;
  UINTN                     NumCpus;
  UINTN                     NumEnabled;
  UINTN                     NumOk;
  UINT64                    NewValue;
  CONST CHAR8               *Done;

  NewValue = (OldValue & ~Mask) | Bits;
  Done     = (NewValue == OldValue) ? "already" : DoneWord;

  //
  // BSP first; the APs are touched only after it took the value.
  //
  if (!TrlWriteMsr (Msr, NewValue)) {
    TrlAppend (Out, OutSize, "%a=skipped: wrmsr #GP", Label);
    return;
  }

  if (!TrlReadMsr (Msr, &Readback) || (Readback != NewValue)) {
    //
    // Clamped or ignored: put the old value back rather than leave a third one.
    //
    TrlAppend (
      Out,
      OutSize,
      "%a=skipped: write not taken, read back 0x%LX, %a",
      Label,
      Readback,
      (TrlWriteMsr (Msr, OldValue) && TrlReadMsr (Msr, &Readback) && (Readback == OldValue)) ? "restored" : "RESTORE FAILED"
      );
    return;
  }

  mTrlMsr    = Msr;
  mTrlMask   = Mask;
  mTrlBits   = Bits;
  mTrlApOk   = 0;
  NumEnabled = 1;
  Status     = gBS->LocateProtocol (&gEfiMpServiceProtocolGuid, NULL, (VOID **)&Mp);
  if (!EFI_ERROR (Status)) {
    Status = Mp->GetNumberOfProcessors (Mp, &NumCpus, &NumEnabled);
  }

  if (!EFI_ERROR (Status) && (NumEnabled > 1)) {
    Status = mTrlApBroken ? EFI_ABORTED : Mp->StartupAllAPs (Mp, TrlApProcedure, TRUE, NULL, TRL_AP_TIMEOUT_US, NULL, NULL);
  }

  if (EFI_ERROR (Status)) {
    mTrlApBroken = TRUE;
    DEBUG ((DEBUG_WARN, "TRL: AP pass for 0x%X failed - %r\n", Msr, Status));
  }

  NumOk = 1 + mTrlApOk;
  TrlAppend (
    Out,
    OutSize,
    "%a=%a(0x%X 0x%LX->0x%LX cpus=%u/%u)",
    Label,
    (NumOk == NumEnabled && !EFI_ERROR (Status)) ? Done : "partial",
    Msr,
    OldValue,
    NewValue,
    (UINT32)NumOk,
    (UINT32)NumEnabled
    );
}

/**
  Read the driver arguments, separated by spaces:
  ratios=a,b,c,d,e,f,g,h eet=0 c1e=0 epb=<1..15> ring=<n>|pin|max.
  No arguments means the default table and nothing else. Also records this
  image's bounds for TrlGpHandler.

  @retval NULL   Opt is set.
  @retval other  reason to skip everything.
**/
STATIC
CONST CHAR8 *
TrlGetOptions (
  IN  EFI_HANDLE   ImageHandle,
  OUT TRL_OPTIONS  *Opt
  )
{
  EFI_STATUS                 Status;
  EFI_LOADED_IMAGE_PROTOCOL  *LoadedImage;
  OC_FLEX_ARRAY              *Options;
  CHAR16                     *Value;
  UINTN                      Found;
  CONST CHAR8                *Reason;

  ZeroMem (Opt, sizeof (*Opt));
  CopyMem (Opt->Ratios, mTrlDefaultRatios, TRL_GROUPS);

  Status = gBS->HandleProtocol (ImageHandle, &gEfiLoadedImageProtocolGuid, (VOID **)&LoadedImage);
  if (EFI_ERROR (Status)) {
    return "cannot read driver arguments";
  }

  mTrlImageStart = (UINTN)LoadedImage->ImageBase;
  mTrlImageEnd   = mTrlImageStart + (UINTN)LoadedImage->ImageSize;

  Status = OcParseLoadOptions (LoadedImage, &Options);
  if (Status == EFI_NOT_FOUND) {
    return NULL;
  }

  if (EFI_ERROR (Status)) {
    return "cannot parse driver arguments";
  }

  Found = 0;

  //
  // No ratios= keeps the default table; a typo of the key is caught as unknown below.
  //
  Value = NULL;
  if (OcParsedVarsGetUnicodeStr (Options, L"ratios", &Value)) {
    ++Found;
    if ((Value == NULL) || !TrlParseRatios (Value, TRL_GROUPS, Opt->Ratios)) {
      Opt->TrlSkip = "bad ratios= argument";
    } else {
      Opt->Explicit = TRUE;
    }
  }

  Value = NULL;
  if (OcParsedVarsGetUnicodeStr (Options, L"eet", &Value)) {
    ++Found;
    Opt->Eet = TRUE;
    if ((Value == NULL) || (StrCmp (Value, L"0") != 0)) {
      Opt->PowerCtlSkip = "bad eet= argument, only eet=0";
    }
  }

  Value = NULL;
  if (OcParsedVarsGetUnicodeStr (Options, L"c1e", &Value)) {
    ++Found;
    Opt->C1e = TRUE;
    if ((Value == NULL) || (StrCmp (Value, L"0") != 0)) {
      Opt->PowerCtlSkip = "bad c1e= argument, only c1e=0";
    }
  }

  Value = NULL;
  if (OcParsedVarsGetUnicodeStr (Options, L"ring", &Value)) {
    ++Found;
    Opt->RingMode = TrlRingRatio;
    if (Value == NULL) {
      Opt->RingSkip = "bad ring= argument";
    } else if (StrCmp (Value, L"pin") == 0) {
      Opt->RingMode = TrlRingPin;
    } else if (StrCmp (Value, L"max") == 0) {
      Opt->RingMode = TrlRingMax;
    } else if (!TrlParseRatios (Value, 1, &Opt->Ring)) {
      Opt->RingSkip = "bad ring= argument";
    }
  }

  Value = NULL;
  if (OcParsedVarsGetUnicodeStr (Options, L"epb", &Value)) {
    ++Found;
    if (  (Value == NULL)
       || !TrlParseRatios (Value, 1, &Opt->Epb)
       || (Opt->Epb < 1)
       || (Opt->Epb > TRL_EPB_MASK))
    {
      Opt->Epb     = 1;
      Opt->EpbSkip = "bad epb= argument, 1 to 15";
    }
  }

  //
  // An unknown or repeated key (e.g. Ratios=, eet=0 eet=0) means the config is not what we think.
  //
  Reason = (Found == Options->Count) ? NULL : "unknown or repeated driver argument";
  OcFlexArrayFree (&Options);
  return Reason;
}

/**
  Validate and write each requested MSR. Called with TrlGpHandler installed.
  The features are independent: one being skipped does not stop the others.
**/
STATIC
VOID
TrlProgram (
  IN     CONST TRL_OPTIONS  *Opt,
  IN OUT CHAR8              *Out,
  IN     UINTN              OutSize
  )
{
  UINT64       PlatformInfo;
  UINT64       FlexRatio;
  UINT64       OldLimit;
  UINT64       OldValue;
  UINT64       NewValue;
  UINT64       PerfStatus;
  UINT32       MaxLeaf;
  UINT32       Ecx;
  BOOLEAN      LimitOk;
  CONST CHAR8  *Reason;

  //
  // Read before any write: also the 1-core cap for ring=<n>.
  //
  LimitOk = TrlReadMsr (TRL_MSR_TURBO_RATIO_LIMIT, &OldLimit);

  //
  // 0x1AD: turbo ratio limits.
  //
  Reason = Opt->TrlSkip;
  if (  (Reason == NULL)
     && (  !LimitOk
        || !TrlReadMsr (TRL_MSR_PLATFORM_INFO, &PlatformInfo)
        || !TrlReadMsr (TRL_MSR_FLEX_RATIO, &FlexRatio)))
  {
    Reason = "rdmsr #GP";
  }

  if (Reason == NULL) {
    DEBUG ((
      DEBUG_INFO,
      "TRL: 0xCE=0x%016LX 0x194=0x%016LX 0x1AD=0x%016LX table=%u,%u,%u,%u,%u,%u,%u,%u\n",
      PlatformInfo,
      FlexRatio,
      OldLimit,
      Opt->Ratios[0],
      Opt->Ratios[1],
      Opt->Ratios[2],
      Opt->Ratios[3],
      Opt->Ratios[4],
      Opt->Ratios[5],
      Opt->Ratios[6],
      Opt->Ratios[7]
      ));

    Reason = TrlValidate (
               PlatformInfo,
               FlexRatio,
               OldLimit,
               Opt->Ratios,
               Opt->Explicit ? TRL_MAX_ABOVE_CURRENT : 0,
               &NewValue
               );
  }

  if (Reason != NULL) {
    TrlAppend (Out, OutSize, "trl=skipped: %a", Reason);
  } else {
    TrlWriteAll (TRL_MSR_TURBO_RATIO_LIMIT, OldLimit, MAX_UINT64, NewValue, "trl", "applied", Out, OutSize);
  }

  //
  // 0x1FC: eet=0 sets bit 19, c1e=0 clears bit 1, in one read-modify-write.
  //
  if (Opt->Eet || Opt->C1e) {
    Reason = Opt->PowerCtlSkip;
    if ((Reason == NULL) && !TrlReadMsr (TRL_MSR_POWER_CTL, &OldValue)) {
      Reason = "rdmsr #GP";
    }

    if (Reason != NULL) {
      TrlAppend (Out, OutSize, "%a=skipped: %a", Opt->Eet ? (Opt->C1e ? "eet,c1e" : "eet") : "c1e", Reason);
    } else {
      DEBUG ((DEBUG_INFO, "TRL: 0x1FC=0x%016LX\n", OldValue));

      //
      // Per-core register: every CPU does its own read-modify-write of bits 19 and 1.
      //
      TrlWriteAll (
        TRL_MSR_POWER_CTL,
        OldValue,
        (Opt->Eet ? TRL_POWER_CTL_EE_DISABLE : 0) | (Opt->C1e ? TRL_POWER_CTL_C1E : 0),
        Opt->Eet ? TRL_POWER_CTL_EE_DISABLE : 0,
        Opt->Eet ? (Opt->C1e ? "eet,c1e" : "eet") : "c1e",
        "disabled",
        Out,
        OutSize
        );
    }
  }

  //
  // 0x1B0: energy/performance bias, per thread.
  //
  if (Opt->Epb != 0) {
    Reason = Opt->EpbSkip;
    if (Reason == NULL) {
      AsmCpuid (CPUID_SIGNATURE, &MaxLeaf, NULL, NULL, NULL);
      Ecx = 0;
      if (MaxLeaf >= CPUID_THERMAL_POWER_MANAGEMENT) {
        AsmCpuid (CPUID_THERMAL_POWER_MANAGEMENT, NULL, NULL, &Ecx, NULL);
      }

      if ((Ecx & TRL_CPUID6_ECX_EPB) == 0) {
        Reason = "no EPB (CPUID.06H:ECX[3] clear)";
      } else if (!TrlReadMsr (TRL_MSR_ENERGY_PERF_BIAS, &OldValue)) {
        Reason = "rdmsr #GP";
      }
    }

    if (Reason != NULL) {
      TrlAppend (Out, OutSize, "epb=skipped: %a", Reason);
    } else {
      TrlWriteAll (TRL_MSR_ENERGY_PERF_BIAS, OldValue, TRL_EPB_MASK, Opt->Epb, "epb", "applied", Out, OutSize);
    }
  }

  //
  // 0x620: ring ratio limits. 0x620 and 0x621 are reported either way.
  //
  if (Opt->RingMode != TrlRingNone) {
    if (!TrlReadMsr (TRL_MSR_RING_RATIO_LIMIT, &OldValue)) {
      TrlAppend (Out, OutSize, "ring=skipped: rdmsr #GP");
    } else {
      DEBUG ((DEBUG_INFO, "TRL: 0x620=0x%016LX\n", OldValue));
      if (Opt->RingSkip != NULL) {
        Reason = Opt->RingSkip;
      } else if (Opt->RingMode == TrlRingMax) {
        //
        // No documented readable fused ring max on Coffee Lake, and a raise past the
        // BIOS ceiling is reportedly ignored: the current max is the highest known safe value.
        //
        Reason = "no fused-max source, current max kept";
      } else if (Opt->RingMode == TrlRingPin) {
        Reason = TrlPinRing (OldValue, &NewValue);
      } else if (!LimitOk || !TrlReadMsr (TRL_MSR_TURBO_RATIO_LIMIT, &NewValue)) {
        Reason = "rdmsr 0x1AD #GP";
      } else {
        //
        // Cap at the lower of the 1-core ratio before and after the trl write.
        //
        Reason = TrlValidateRing (OldValue, (UINT8)MIN (OldLimit & 0xFF, NewValue & 0xFF), Opt->Ring, &NewValue);
      }

      if (Reason != NULL) {
        TrlAppend (Out, OutSize, "ring=skipped(0x620=0x%LX): %a", OldValue, Reason);
      } else {
        TrlWriteAll (TRL_MSR_RING_RATIO_LIMIT, OldValue, MAX_UINT64, NewValue, "ring", "applied", Out, OutSize);
      }
    }

    if (TrlReadMsr (TRL_MSR_UNCORE_PERF_STATUS, &PerfStatus)) {
      TrlAppend (Out, OutSize, "0x621=0x%LX", PerfStatus);
    }
  }
}

STATIC
VOID
TrlApply (
  IN  EFI_HANDLE  ImageHandle,
  OUT CHAR8       *Out,
  IN  UINTN       OutSize
  )
{
  EFI_STATUS             Status;
  EFI_CPU_ARCH_PROTOCOL  *Cpu;
  TRL_OPTIONS            Opt;
  UINT32                 Eax;
  UINT32                 Ebx;
  UINT32                 Ecx;
  UINT32                 Edx;
  CONST CHAR8            *Reason;

  Reason = TrlGetOptions (ImageHandle, &Opt);
  if (Reason != NULL) {
    AsciiSPrint (Out, OutSize, "skipped: %a", Reason);
    return;
  }

  AsmCpuid (CPUID_SIGNATURE, &Eax, &Ebx, &Ecx, &Edx);
  if (  (Eax < CPUID_VERSION_INFO)
     || (Ebx != CPUID_SIGNATURE_GENUINE_INTEL_EBX)
     || (Edx != CPUID_SIGNATURE_GENUINE_INTEL_EDX)
     || (Ecx != CPUID_SIGNATURE_GENUINE_INTEL_ECX))
  {
    AsciiSPrint (Out, OutSize, "skipped: not GenuineIntel");
    return;
  }

  AsmCpuid (CPUID_VERSION_INFO, &Eax, NULL, NULL, NULL);
  if (!TrlIsSupportedCpu (Eax)) {
    AsciiSPrint (Out, OutSize, "skipped: unsupported CPU 0x%X", Eax);
    return;
  }

  Status = gBS->LocateProtocol (&gEfiCpuArchProtocolGuid, NULL, (VOID **)&Cpu);
  if (!EFI_ERROR (Status)) {
    Status = Cpu->RegisterInterruptHandler (Cpu, EXCEPT_IA32_GP_FAULT, TrlGpHandler);
  }

  if (EFI_ERROR (Status)) {
    AsciiSPrint (Out, OutSize, "skipped: cannot hook #GP - %r", Status);
    return;
  }

  TrlProgram (&Opt, Out, OutSize);

  Cpu->RegisterInterruptHandler (Cpu, EXCEPT_IA32_GP_FAULT, NULL);
}

EFI_STATUS
EFIAPI
TurboRatioLimitEntry (
  IN EFI_HANDLE        ImageHandle,
  IN EFI_SYSTEM_TABLE  *SystemTable
  )
{
  EFI_STATUS  Status;
  CHAR8       Result[320];

  Result[0] = '\0';
  TrlApply (ImageHandle, Result, sizeof (Result));
  DEBUG ((DEBUG_INFO, "TRL: %a\n", Result));

  Status = gRT->SetVariable (
                  TRL_STATUS_NAME,
                  &mTrlStatusGuid,
                  EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS,
                  AsciiStrLen (Result),
                  Result
                  );
  if (EFI_ERROR (Status)) {
    DEBUG ((DEBUG_WARN, "TRL: Cannot set %s - %r\n", TRL_STATUS_NAME, Status));
  }

  return EFI_SUCCESS;
}
