import 'account_service.dart';

/// Chameleon's built-in Supabase backend (project "caption-maker", ref hsirophorfmfwiacrvjn, eu-central-1).
/// Only the public publishable key lives here: it is safe to ship in the app, and every table and the
/// chameleon-assets bucket are protected by row level security (auth.uid() = user_id).
/// Never put a service_role or sb_secret_ key in the app.
const builtInSupabaseUrl = 'https://hsirophorfmfwiacrvjn.supabase.co';
const builtInSupabaseKey = 'sb_publishable_Y--hwBG50Q-Y0Y191XVmYg_fAH_T1TZ';

/// Used out of the box, so sign-in and Cloud Sync work without any server setup.
const builtInBackend = AccountConfig(builtInSupabaseUrl, builtInSupabaseKey);
