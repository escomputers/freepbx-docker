# Image changelog

## 17-nofail2ban-r5

- Updated 33 Debian packages, including Apache 2.4.72 and glibc 2.36-9+deb12u15.

## 17-nofail2ban-r4

- Upgraded Asterisk from 21.10.2 to 22.12.0 LTS.
- To support upgrades from Asterisk 21 to 22 with existing volumes, the container now refreshes Asterisk’s bundled XML documentation at startup if it is missing or outdated.
- Updated Debian security packages, including PHP 8.2.36.
- Added a link to the release notes in the image description.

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
