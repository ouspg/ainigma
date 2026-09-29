## Bootstrapping

```sh
vp -C packages/publisher run ainigma offering create \
  --offering software-hardware-security-autumn-2026 \
  --definition software-hardware-security \
  --code IC00AJ74 \
  --owner <AUTH_USER_UUID> \
  --verification external_membership \
  --github-organization-id 320458245 \
  --github-organization ainigma-test \
  --github-template-owner ouspg \
  --github-template-repository SoftwareHardwareSec-template \
  --github-email-domain nicce.dev
```
