/*
 * NUC9i9QNX instant-wake fix (macOS only).
 * DSDT: every PCIe root port's _PRW returns GPRW (0x69, 0x04); macOS DarkWakes every ~53 s with no reason.
 * Pair with the ACPI patch renaming the DSDT method GPRW -> XPRW (Find 4750525702, Replace 5850525702).
 * Only GPE 0x69 (PCIe PME) is neutralised; 0x6D (XHC, GLAN, HDAS) stays, so USB keyboard/mouse wake works like a real Mac.
 */
DefinitionBlock ("", "SSDT", 2, "NUC9", "GPRW", 0x00000000)
{
    External (XPRW, MethodObj)    // 2 Arguments

    Method (GPRW, 2, NotSerialized)
    {
        If (_OSI ("Darwin"))
        {
            If ((0x69 == Arg0))
            {
                Return (Package (0x02)
                {
                    0x69,
                    Zero
                })
            }
        }

        Return (XPRW (Arg0, Arg1))
    }
}
