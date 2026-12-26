import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/landing_settings.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../domain/services/legal_consent_service.dart';
import '../../components/controls.dart';
import '../../components/interactive_card.dart';
import '../../components/scope.dart';
import '../../components/sketch_art.dart';
import '../../components/theme.dart' show appRadius;
import '../../components/tokens.dart';

/// Shown once: the installed apps open here the first time.
const introSeenKey = 'annotations.intro_seen';

/// The installed first start (installed-app rule 9882f515): three short
/// screens at most, native legal consent gate, then the writer workspace.
class IntroPage extends StatefulWidget {
  const IntroPage({super.key});

  static const screens = [
    (SketchScene.writing, 'intro1Title', 'intro1Text'),
    (SketchScene.tasks, 'intro2Title', 'intro2Text'),
    (SketchScene.sharing, 'intro3Title', 'intro3Text'),
  ];

  @override
  State<IntroPage> createState() => _IntroPageState();
}

class _IntroPageState extends State<IntroPage> {
  static const _consentService = AnnotationsLegalConsentService();

  int _step = 0;
  bool _acceptedLegal = false;
  bool _showConsentError = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExistingConsent());
  }

  Future<void> _loadExistingConsent() async {
    final accepted = await _consentService.hasAcceptedLocally();
    if (mounted && accepted) {
      setState(() {
        _acceptedLegal = true;
        _showConsentError = false;
      });
    }
  }

  Future<void> _done() async {
    if (!_acceptedLegal) {
      setState(() => _showConsentError = true);
      return;
    }
    await _consentService.recordLocalAcceptance();
    if (mounted) {
      final installed = AppScope.of(context).installed;
      if (installed != null && installed.signedIn) {
        unawaited(
          _consentService.syncPendingWithGateway(
            client: installed.client,
            gatewayOrigin: installed.auth.gatewayBaseUrl,
            headersFor: ({bool mutation = false}) =>
                installed.headers(mutation: mutation),
          ),
        );
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(introSeenKey, true);
    } catch (_) {}
    if (mounted) context.go('/v1/write');
  }

  Widget _buildLegalGate(BuildContext context) {
    final c = context.colors;
    final theme = Theme.of(context).textTheme;
    return Container(
      key: const Key('intro-legal-gate'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(
          color: _showConsentError && !_acceptedLegal ? c.danger : c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('legalConsentTitle'),
            style: theme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              AppLink(
                key: const Key('intro-legal-privacy'),
                label: context.tr('footerPrivacy'),
                onTap: () => launchUrl(
                  Uri.parse(LandingSettings.privacy),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              AppLink(
                key: const Key('intro-legal-terms'),
                label: context.tr('footerTerms'),
                onTap: () => launchUrl(
                  Uri.parse(LandingSettings.terms),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              AppLink(
                key: const Key('intro-legal-consent-link'),
                label: context.tr('footerConsent'),
                onTap: () => launchUrl(
                  Uri.parse(LandingSettings.consent),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          track(
            'intro.legal.accept',
            InkWell(
              key: const Key('intro-legal-consent'),
              borderRadius: BorderRadius.circular(appRadius),
              onTap: () => setState(() {
                _acceptedLegal = !_acceptedLegal;
                if (_acceptedLegal) _showConsentError = false;
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Checkbox(
                      key: const Key('intro-legal-checkbox'),
                      value: _acceptedLegal,
                      onChanged: (value) => setState(() {
                        _acceptedLegal = value == true;
                        if (_acceptedLegal) _showConsentError = false;
                      }),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        context.tr('legalConsentCheckbox'),
                        style: theme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_showConsentError && !_acceptedLegal) ...[
            const SizedBox(height: 6),
            Text(
              context.tr('legalConsentRequired'),
              key: const Key('intro-legal-error'),
              style: theme.bodySmall?.copyWith(color: c.danger),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (scene, title, text) = IntroPage.screens[_step];
    final last = _step == IntroPage.screens.length - 1;
    final theme = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      key: Key('intro-art-$_step'),
                      height: 200,
                      child: SketchArt(scene),
                    ),
                    const SizedBox(height: 32),
                    Text(
                      context.tr(title),
                      key: Key('intro-title-$_step'),
                      style: theme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      context.tr(text),
                      style: theme.bodyLarge!.copyWith(
                        color: context.colors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 20),
                    _buildLegalGate(context),
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        for (var i = 0; i < IntroPage.screens.length; i++)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(right: 6),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i == _step
                                  ? context.colors.accent
                                  : context.colors.border,
                            ),
                          ),
                        const Spacer(),
                        if (!last)
                          track(
                            'intro.skip',
                            AppButton.subtle(
                              key: const Key('intro-skip'),
                              label: context.tr('introSkip'),
                              onPressed: _done,
                            ),
                          ),
                        const SizedBox(width: 8),
                        track(
                          'intro.next',
                          AppButton.primary(
                            key: const Key('intro-next'),
                            label: context.tr(
                              last ? 'introStart' : 'introNext',
                            ),
                            onPressed: last
                                ? _done
                                : () => setState(() => _step++),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
