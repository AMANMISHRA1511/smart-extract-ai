# SmartExtract Google sign-in

Use a separate Google Cloud project with SmartExtract branding. Create a Web application OAuth client with the exact JavaScript origin https://smartextract-ai-aman.ashish-mishr-2686.chatgpt.site and add the intended account as a test user if applicable. Set clientId in mobile_app/web/account.js at deployment. No client secret or Supabase configuration is used.

Run node test/account.cjs and node test/local_login.cjs from mobile_app. Test live Google sign-in in a standalone browser. Missing configuration blocks sign-in.

Google Identity Services returns a credential which the browser checks against Google public keys for local workspace selection. Local records are unencrypted. A server must independently authenticate requests before granting any cloud data access.

Back up existing invoices before migrating. Google subject IDs differ from Supabase IDs. Previously linked or account-specific records remain in their old browser namespaces and require backup restore. Unlinked legacy storage can be linked after existing lock verification. Keep the original store login unchanged.
