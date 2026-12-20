# DavCOS Secure Boot enrollment
# The helper performs certificate validation and submits missing MOKs together.
[group('Secure Boot')]
enroll-secure-boot-keys:
    sudo /usr/bin/bash /usr/libexec/davcos/enroll-secure-boot-keys
