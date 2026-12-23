"""Metadata for the local Odin developer bundle."""


import hashlib
import os


def bundle_plist(checkout, namespace_stat, app_stat):
    """Return metadata bound to the checkout and the published directory inode."""
    return {
        "CFBundleName": "AI Usage Gauge",
        "CFBundleDisplayName": "AI Usage Gauge",
        "CFBundleExecutable": "ai-usage-gauge-app",
        "CFBundleIdentifier": "com.tacogips.ai-usage-gauge.odin.dev",
        "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleIconFile": "AppIcon.icns",
        "NSPrincipalClass": "NSApplication",
        "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "RavenBundleProvenance": {
            "SchemaVersion": 1,
            "CheckoutSHA256": hashlib.sha256(os.fsencode(checkout)).hexdigest(),
            "NamespaceDevice": namespace_stat.st_dev,
            "NamespaceInode": namespace_stat.st_ino,
            "AppDevice": app_stat.st_dev,
            "AppInode": app_stat.st_ino,
        },
    }
