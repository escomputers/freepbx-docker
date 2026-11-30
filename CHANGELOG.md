# Image changelog

## 17-nofail2ban-r3

- Updated Debian security packages.
- Scoped `--clean-all` to the selected Compose project and its volumes.
- Validated RTP port ranges and stopped startup if either firewall rule could not be added.
- Switched Debian Snapshot downloads to HTTPS from the start of the build.
- Made Postfix require TLS for outgoing mail by default on new installations.
- Published the image to Docker Hub and GHCR with a signed GitHub build provenance attestation.

## 17-nofail2ban-r2

- Started FreePBX and its module services with `fwconsole start` on existing installations.
- Fixed the FreePBX installer to return exit code zero after a successful installation.

## 17-nofail2ban-r1

- Applied 104 Debian package updates, including PHP 8.2.35.
- Applied the bundled updates to existing volumes before starting services.
- Started Apache directly as PID 1.

## 17

- Legacy FreePBX 17 image with integrated Fail2ban. Maintenance and security updates have ended.
