# Web account sign-in

Before switching, download a backup under Invoices. Existing local data stays in its original browser storage. After sign-in restore only the backup belonging to that account. Account workspaces are browser-local, unencrypted and separated by Supabase user ID. Google and phone can create different IDs. This is not a cloud database or a security boundary against someone with browser storage access.

1. In Supabase Auth enable Google with a Google OAuth web client. Register the Supabase callback URL in Google. Allow the exact deployed site URL with trailing slash in Supabase redirects.
2. Enable phone authentication, configure SMS delivery, restrict destinations and set rate limits before allowing traffic. SMS may incur charges.
3. Set authUrl to the Supabase project HTTPS URL without trailing slash and publishableKey to its public publishable key in mobile_app/web/account.js before building. Both blank retains local mode. Never put service keys or provider secrets here.
4. Build and deploy the web app. Test both methods on a staging origin with approved test accounts. Sign out via the lock menu. Reload requires a new login. Device unlock is a secondary local lock.
