
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/tenant_context_service.dart';
import '../widgets/bottom_nav.dart';
import 'admin_users_screen.dart';
import 'login_screen.dart';
import 'manage_users_screen.dart';
import 'manage_users_folders_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final StreamSubscription<User?> _authSub;

  final TenantContextService _tenantContextService = TenantContextService();

  User? _currentUser;
  Future<_ProfileBootstrapState>? _bootstrapFuture;

  bool _isLoggingOut = false;
  bool _isDeletingAccount = false;

  bool get _isBusy => _isLoggingOut || _isDeletingAccount;

  @override
  void initState() {
    super.initState();
    _currentUser = FirebaseAuth.instance.currentUser;
    _bootstrapFuture = _buildBootstrapForUser(_currentUser);

    _authSub = FirebaseAuth.instance.authStateChanges().listen((user) {
      if (!mounted) return;

      final previousUid = _currentUser?.uid;
      final nextUid = user?.uid;

      if (previousUid == nextUid) return;

      setState(() {
        _currentUser = user;
        _bootstrapFuture = _buildBootstrapForUser(user);
      });
    });
  }

  @override
  void dispose() {
    _authSub.cancel();
    super.dispose();
  }

  bool _isAuthOrPermissionError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains(TenantContextService.kSignedOutMessage.toLowerCase()) ||
        msg.contains("permission-denied") ||
        msg.contains("permission denied") ||
        msg.contains("unauthenticated") ||
        msg.contains("user is not signed in") ||
        msg.contains("requires authentication") ||
        msg.contains("user_signed_out") ||
        msg.contains("user signed out");
  }

  Future<_ProfileBootstrapState> _buildBootstrapForUser(User? user) async {
    if (user == null) {
      return const _ProfileBootstrapState.signedOut();
    }

    try {
      Map<String, dynamic>? rootProfile =
      await _tenantContextService.tryGetCurrentUserProfileCacheOnly();

      rootProfile ??= await _tenantContextService.tryGetCurrentUserProfile();

      if (rootProfile == null) {
        return const _ProfileBootstrapState.error(
          message: "Unable to load profile.",
        );
      }

      final tenantId = (rootProfile["tenantId"] ?? "").toString().trim();
      if (tenantId.isEmpty) {
        return const _ProfileBootstrapState.missingTenant();
      }

      final tenantUserRef = FirebaseFirestore.instance
          .collection("tenants")
          .doc(tenantId)
          .collection("users")
          .doc(user.uid);

      Map<String, dynamic>? tenantUserData;

      try {
        final cached =
        await tenantUserRef.get(const GetOptions(source: Source.cache));
        if (cached.exists) {
          tenantUserData = cached.data();
        }
      } catch (_) {}

      tenantUserData ??= await () async {
        try {
          final live = await tenantUserRef.get();
          return live.data();
        } catch (_) {
          return null;
        }
      }();

      final merged = <String, dynamic>{
        ...rootProfile,
        ...?tenantUserData,
      };

      final name = (merged["name"] ?? "Unknown").toString().trim();
      final email = (merged["email"] ?? "").toString().trim();
      final role = (merged["role"] ?? "staff").toString().trim();

      return _ProfileBootstrapState.ready(
        tenantId: tenantId,
        name: name.isEmpty ? "Unknown" : name,
        email: email,
        role: role.isEmpty ? "staff" : role,
      );
    } catch (e) {
      if (_isAuthOrPermissionError(e)) {
        return const _ProfileBootstrapState.signedOut();
      }

      final message = e.toString().replaceFirst("Exception: ", "").trim();
      return _ProfileBootstrapState.error(
        message: message.isEmpty ? "Unable to load profile." : message,
      );
    }
  }

  Future<void> logout() async {
    if (_isBusy) return;

    FocusManager.instance.primaryFocus?.unfocus();

    if (mounted) {
      setState(() => _isLoggingOut = true);
    }

    try {
      await FirebaseAuth.instance.signOut();

      if (!mounted) return;

      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
            (route) => false,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoggingOut = false);
    }
  }

  Future<bool> _showDeleteConfirmation() async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text("Delete Account?"),
        content: const SingleChildScrollView(
          child: Text(
            "This action is permanent.\n\n"
                "Your Firebase login account and your two user profile records "
                "will be deleted.\n\n"
                "Your company's business data will NOT be deleted. "
                "Products, orders, stock records, movement history, reports "
                "and other company records will remain.\n\n"
                "You will no longer be able to sign in using this account.\n\n"
                "Are you sure you want to permanently delete your account?",
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text("Cancel"),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text("Delete Account"),
          ),
        ],
      ),
    );

    return result ?? false;
  }

  Future<String?> _askForPassword() async {
    final controller = TextEditingController();
    final focusNode = FocusNode();

    void closeDialog(
        BuildContext dialogContext, {
          String? password,
        }) {
      focusNode.unfocus();
      FocusManager.instance.primaryFocus?.unfocus();
      Navigator.of(dialogContext, rootNavigator: true).pop(password);
    }

    final result = await showDialog<String>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text("Verify Your Identity"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              "Enter your current password to confirm your identity "
                  "before deleting your account.",
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              focusNode: focusNode,
              obscureText: true,
              autofocus: false,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (password) {
                if (password.isEmpty) return;
                closeDialog(dialogContext, password: password);
              },
              decoration: const InputDecoration(
                labelText: "Current password",
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => closeDialog(dialogContext),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              final password = controller.text;
              if (password.isEmpty) return;
              closeDialog(dialogContext, password: password);
            },
            child: const Text("Continue"),
          ),
        ],
      ),
    );

    // Allow the dialog transition and keyboard/focus teardown to complete
    // before disposing the objects used by the dialog's TextField.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    focusNode.dispose();
    controller.dispose();

    return result;
  }

  String _deleteErrorMessage(FirebaseFunctionsException error) {
    switch (error.code) {
      case "failed-precondition":
        return error.message ??
            "Your account cannot be deleted yet. If you are the company "
                "owner or the final administrator, transfer ownership "
                "or use the company deletion process first.";
      case "unauthenticated":
        return "Your session has expired. Please sign in again.";
      case "permission-denied":
        return error.message ?? "You are not authorised to perform this action.";
      case "not-found":
        return error.message ?? "Your user profile could not be found.";
      case "unavailable":
        return "The service is temporarily unavailable. Please try again.";
      default:
        return error.message ??
            "Unable to delete your account. Please try again.";
    }
  }

  Future<void> deleteAccount() async {
    if (_isBusy) return;

    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      _showDeleteError("You must be signed in to delete your account.");
      return;
    }

    // This implementation supports the email/password sign-in method.
    final hasPasswordProvider = user.providerData.any(
          (provider) => provider.providerId == "password",
    );

    if (!hasPasswordProvider || user.email == null || user.email!.isEmpty) {
      _showDeleteError(
        "This account does not appear to use email and password sign-in. "
            "Please contact support for assistance.",
      );
      return;
    }

    final confirmed = await _showDeleteConfirmation();

    if (!confirmed || !mounted) return;

    final password = await _askForPassword();

    if (password == null || password.isEmpty || !mounted) return;

    FocusManager.instance.primaryFocus?.unfocus();

    setState(() => _isDeletingAccount = true);

    try {
      // Reauthenticate the current user before performing this sensitive action.
      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: password,
      );

      await user.reauthenticateWithCredential(credential);

      if (!mounted) return;

      // Call the deployed Cloud Function.
      final callable = FirebaseFunctions.instanceFor(
        region: "us-central1",
      ).httpsCallable("deleteOwnAccount");

      await callable.call();

      // The Cloud Function has deleted the Firebase Authentication account
      // and the two user-profile documents.
      await FirebaseAuth.instance.signOut();

      if (!mounted) return;

      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
            (route) => false,
      );
    } on FirebaseAuthException catch (error) {
      if (!mounted) return;

      setState(() => _isDeletingAccount = false);

      String message;

      switch (error.code) {
        case "wrong-password":
        case "invalid-credential":
          message = "The password you entered is incorrect.";
          break;
        case "requires-recent-login":
          message = "Please sign in again before deleting your account.";
          break;
        case "network-request-failed":
          message = "No internet connection. Please try again.";
          break;
        default:
          message = error.message ?? "Identity verification failed.";
      }

      _showDeleteError(message);
    } on FirebaseFunctionsException catch (error) {
      if (!mounted) return;

      setState(() => _isDeletingAccount = false);
      _showDeleteError(_deleteErrorMessage(error));
    } catch (error) {
      if (!mounted) return;

      setState(() => _isDeletingAccount = false);
      _showDeleteError(
        "Unable to delete your account. Check your internet connection "
            "and try again.",
      );
    }
  }

  void _showDeleteError(String message) {
    if (!mounted) return;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text("Account Deletion"),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text("OK"),
          ),
        ],
      ),
    );
  }

  Widget _actionTile({
    required String title,
    required VoidCallback onTap,
    required double radius,
    required double fontSize,
    required double verticalPadding,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.symmetric(
        horizontal: 14,
        vertical: verticalPadding,
      ),
      title: Text(title, style: TextStyle(fontSize: fontSize)),
      tileColor: Colors.grey.shade200,
      trailing: const Icon(Icons.arrow_forward_ios, size: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
      ),
      onTap: _isBusy
          ? null
          : () {
        FocusManager.instance.primaryFocus?.unfocus();
        onTap();
      },
    );
  }

  AppBar _buildAppBar() {
    return AppBar(
      backgroundColor: const Color(0xff0B1E40),
      centerTitle: false,
      titleSpacing: 16,
      automaticallyImplyLeading: false,
      leadingWidth: 0,
      leading: null,
      title: const Text(
        "Profile",
        style: TextStyle(color: Colors.white),
      ),
    );
  }

  Widget _buildScaffoldShell({
    required Widget body,
    bool showBottomNav = true,
  }) {
    return Scaffold(
      appBar: _buildAppBar(),
      body: body,
      bottomNavigationBar: showBottomNav
          ? const BottomNav(
        currentIndex: 3,
        hasFab: false,
        isRootScreen: true,
      )
          : null,
    );
  }

  Widget _buildLoadingScaffold() {
    return _buildScaffoldShell(
      body: const SafeArea(
        child: Column(
          children: [
            LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: Center(
                child: CircularProgressIndicator(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageScaffold({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return _buildScaffoldShell(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 56, color: Colors.grey.shade500),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.grey.shade700,
                      fontSize: 14,
                      height: 1.35,
                    ),
                  ),
                  if (action != null) ...[
                    const SizedBox(height: 20),
                    action,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProfileBody(_ProfileBootstrapState state) {
    final name = state.name!;
    final email = state.email!;
    final role = state.role!;

    return PopScope(
      canPop: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;

          final isTablet = w >= 600;

          final horizontalPadding = isTablet ? 32.0 : 20.0;
          final topPadding = h < 650 ? 16.0 : 24.0;

          final avatarRadius =
          isTablet ? 52.0 : (h < 650 ? 38.0 : 45.0);
          final avatarFont =
          isTablet ? 40.0 : (h < 650 ? 28.0 : 35.0);

          final emailFont = isTablet ? 20.0 : 18.0;
          final roleFont = isTablet ? 15.0 : 13.0;

          final sectionGap = isTablet ? 20.0 : 14.0;
          final tileRadius = isTablet ? 14.0 : 10.0;
          final tileFont = isTablet ? 17.0 : 16.0;
          final tileVerticalPadding = isTablet ? 6.0 : 2.0;

          final cardRadius = isTablet ? 18.0 : 14.0;

          return SafeArea(
            child: SingleChildScrollView(
              keyboardDismissBehavior:
              ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                topPadding,
                horizontalPadding,
                24,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF6F6FB),
                      borderRadius: BorderRadius.circular(cardRadius),
                    ),
                    padding: EdgeInsets.all(isTablet ? 24 : 18),
                    child: Column(
                      children: [
                        CircleAvatar(
                          radius: avatarRadius,
                          child: Text(
                            name.isNotEmpty ? name[0].toUpperCase() : "?",
                            style: TextStyle(fontSize: avatarFont),
                          ),
                        ),
                        SizedBox(height: isTablet ? 18 : 14),
                        Text(
                          email.isEmpty ? "No email" : email,
                          style: TextStyle(fontSize: emailFont),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          "Role: $role",
                          style: TextStyle(
                            color: Colors.grey,
                            fontSize: roleFont,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: sectionGap),
                  if (role == "admin") ...[
                    _actionTile(
                      title: "All Past Orders",
                      radius: tileRadius,
                      fontSize: tileFont,
                      verticalPadding: tileVerticalPadding,
                      onTap: () {
                        if (!mounted) return;
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const AdminUsersScreen(),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    _actionTile(
                      title: "Manage Users",
                      radius: tileRadius,
                      fontSize: tileFont,
                      verticalPadding: tileVerticalPadding,
                      onTap: () {
                        if (!mounted) return;
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const ManageUsersScreen(),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    _actionTile(
                      title: "Manage User Folders",
                      radius: tileRadius,
                      fontSize: tileFont,
                      verticalPadding: tileVerticalPadding,
                      onTap: () {
                        if (!mounted) return;
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                            const ManageUsersFoldersScreen(),
                          ),
                        );
                      },
                    ),
                    SizedBox(height: sectionGap),
                  ],
                  ElevatedButton(
                    onPressed: _isBusy ? null : logout,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      minimumSize: const Size(double.infinity, 50),
                      padding: EdgeInsets.symmetric(
                        vertical: isTablet ? 16 : 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          isTablet ? 14 : 12,
                        ),
                      ),
                    ),
                    child: _isLoggingOut
                        ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.white,
                      ),
                    )
                        : const Text("LOG OUT"),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    onPressed: _isBusy ? null : deleteAccount,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: const BorderSide(color: Colors.red),
                      minimumSize: const Size(double.infinity, 50),
                      padding: EdgeInsets.symmetric(
                        vertical: isTablet ? 16 : 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          isTablet ? 14 : 12,
                        ),
                      ),
                    ),
                    child: _isDeletingAccount
                        ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: Colors.red,
                      ),
                    )
                        : const Text("Delete Account"),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final future = _bootstrapFuture ?? _buildBootstrapForUser(_currentUser);

    return FutureBuilder<_ProfileBootstrapState>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done && !_isBusy) {
          return _buildLoadingScaffold();
        }

        final state = snapshot.data ??
            const _ProfileBootstrapState.error(
              message: "Unable to load profile.",
            );

        if (state.isSignedOut) {
          return _buildMessageScaffold(
            icon: Icons.lock_outline,
            title: "Not signed in",
            message: "Please sign in to access your profile.",
          );
        }

        if (state.isMissingTenant) {
          return _buildMessageScaffold(
            icon: Icons.apartment_outlined,
            title: "Tenant not found",
            message: "Your account is not assigned to a tenant yet.",
          );
        }

        if (!state.isReady) {
          return _buildMessageScaffold(
            icon: Icons.error_outline,
            title: "Unable to load profile",
            message: state.message ?? "Something went wrong.",
            action: ElevatedButton(
              onPressed: () {
                if (!mounted) return;
                setState(() {
                  _bootstrapFuture = _buildBootstrapForUser(_currentUser);
                });
              },
              child: const Text("Retry"),
            ),
          );
        }

        return Stack(
          children: [
            _buildScaffoldShell(
              body: _buildProfileBody(state),
            ),
            if (_isBusy)
              Positioned.fill(
                child: AbsorbPointer(
                  absorbing: true,
                  child: Container(
                    color: Colors.black.withOpacity(0.35),
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 28,
                            vertical: 22,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 16),
                              Text(
                                _isDeletingAccount
                                    ? "Deleting account..."
                                    : "Signing out...",
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ProfileBootstrapState {
  final String? tenantId;
  final String? name;
  final String? email;
  final String? role;
  final bool isSignedOut;
  final bool isMissingTenant;
  final String? message;

  const _ProfileBootstrapState._({
    required this.tenantId,
    required this.name,
    required this.email,
    required this.role,
    required this.isSignedOut,
    required this.isMissingTenant,
    required this.message,
  });

  const _ProfileBootstrapState.ready({
    required String tenantId,
    required String name,
    required String email,
    required String role,
  }) : this._(
    tenantId: tenantId,
    name: name,
    email: email,
    role: role,
    isSignedOut: false,
    isMissingTenant: false,
    message: null,
  );

  const _ProfileBootstrapState.signedOut()
      : this._(
    tenantId: null,
    name: null,
    email: null,
    role: null,
    isSignedOut: true,
    isMissingTenant: false,
    message: null,
  );

  const _ProfileBootstrapState.missingTenant()
      : this._(
    tenantId: null,
    name: null,
    email: null,
    role: null,
    isSignedOut: false,
    isMissingTenant: true,
    message: null,
  );

  const _ProfileBootstrapState.error({
    required String message,
  }) : this._(
    tenantId: null,
    name: null,
    email: null,
    role: null,
    isSignedOut: false,
    isMissingTenant: false,
    message: message,
  );

  bool get isReady =>
      tenantId != null &&
          tenantId!.trim().isNotEmpty &&
          name != null &&
          email != null &&
          role != null;
}