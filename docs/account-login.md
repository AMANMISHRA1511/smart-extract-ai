# Web account sign-in

Before switching, download a backup under Invoices. Existing local data stays in its original browser storage. After sign-in restore only the backup belonging to that account. Account workspaces are browser-local, unencrypted and separated by Supabase user ID. Only a verified Google email can sign in. Registration requires full name, business name and an Indian mobile number. The number is unverified. Profile details are stored only in this browser. Use the lock icon and Edit profile to change them. Without credentials the web application stays locked. This is not a cloud database or a security boundary against someone with browser storage access.

1. In Supabase Auth enable Google with a Google OAuth web client. Register the Supabase callback URL in Google. Allow the exact deployed site URL with trailing slash in Supabase redirects.
2. Use Google as the sole identity provider. Disable email/password, anonymous access and phone authentication. No SMS provider is needed.
3. Set authUrl to the Supabase project HTTPS URL without trailing slash and publishableKey to its public publishable key in mobile_app/web/account.js before building. Missing configuration disables sign-in. Never put service keys or provider secrets here.
4. Build and deploy the web app. Test Google sign-in on a staging origin with approved test accounts. Sign out via the lock menu. Reload requires a new login. Device unlock is a secondary local lock.
