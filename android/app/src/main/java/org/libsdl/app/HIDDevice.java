// From Amethyst-Android (commit 9423d6054115767b56de7ed0b83ed18fc1eba3c2), SDL3's Android Java side with Amethyst's
// changes for a game whose SDL runs in the game's JVM; Vesper only swaps Amethyst's launcher classes for CallbackBridge.
/*
 * This file is part of SDL3 android-project java code.
 * Licensed under the zlib license: https://www.libsdl.org/license.php
 */

package org.libsdl.app;

import android.hardware.usb.UsbDevice;

interface HIDDevice
{
    public int getId();
    public int getVendorId();
    public int getProductId();
    public String getSerialNumber();
    public int getVersion();
    public String getManufacturerName();
    public String getProductName();
    public UsbDevice getDevice();
    public boolean open();
    public int writeReport(byte[] report, boolean feature);
    public boolean readReport(byte[] report, boolean feature);
    public void setFrozen(boolean frozen);
    public void close();
    public void shutdown();
}
