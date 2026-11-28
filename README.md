# SSH Auto Key

WD My Cloud OS5 application for restoring root SSH files after NAS startup.

Target: WDMyCloudEX4100, PHP 7.4, BusyBox 1.30.1.

The standard application start.sh launches a background worker and returns immediately. The worker waits for WD boot and module readiness, restores a validated archive restricted to /home/root/.ssh, and exits. No WD startup scripts are modified.

Development status: initial implementation, not yet packaged or tested on hardware.
