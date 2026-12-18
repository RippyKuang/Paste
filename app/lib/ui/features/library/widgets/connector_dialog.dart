import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../data/services/browser_connector.dart';
import '../../../core/theme.dart';

Future<void> showConnectorDialog(
  BuildContext context,
  BrowserConnector connector,
) async {
  try {
    await showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: connector,
        builder: (context, _) {
          final code = connector.pairingCode;
          return AlertDialog(
            title: const Text('浏览器扩展', style: TextStyle(fontSize: 18)),
            content: SizedBox(
              width: 410,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '在 Firefox 或 Chrome 安装 Paste Connector，打开论文网页，点击扩展图标即可导入当前文库。',
                      style: TextStyle(fontSize: 14),
                    ),
                    const SizedBox(height: 14),
                    if (connector.error case final error?)
                      Text(
                        error,
                        style: const TextStyle(color: PasteColors.crimson),
                      ),
                    if (connector.enabled) ...[
                      Row(
                        children: [
                          const Icon(
                            Icons.link_rounded,
                            size: 18,
                            color: PasteColors.emerald,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '已开启 · 已配对 ${connector.clientCount} 个浏览器',
                            style: const TextStyle(fontSize: 13.5),
                          ),
                        ],
                      ),
                      if (code != null) ...[
                        const SizedBox(height: 12),
                        const Text(
                          '在扩展中输入一次性配对码',
                          style: TextStyle(fontSize: 13.5),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: PasteColors.toolbarBg,
                            border: Border.all(color: PasteColors.border),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  code,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 3,
                                    fontSize: 23,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '复制配对码',
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(text: code),
                                ),
                                icon: const Icon(Icons.copy_rounded, size: 18),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 5),
                        const Text(
                          '5 分钟内有效。配对完成前请保持此窗口打开。',
                          style: TextStyle(
                            fontSize: 12,
                            color: PasteColors.inkMuted,
                          ),
                        ),
                      ] else
                        OutlinedButton.icon(
                          onPressed: connector.newCode,
                          icon: const Icon(Icons.add, size: 17),
                          label: const Text('生成配对码'),
                        ),
                    ] else
                      FilledButton.icon(
                        icon: const Icon(Icons.extension_outlined, size: 17),
                        label: Text(connector.starting ? '正在开启…' : '开启并配对'),
                        onPressed: connector.starting
                            ? null
                            : () async {
                                await connector.enable();
                                if (context.mounted) connector.newCode();
                              },
                      ),
                    const SizedBox(height: 14),
                    const Text(
                      '仅接受本机已配对扩展的导入。使用时请保持 Paste 运行，关闭连接会撤销所有配对。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: PasteColors.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              if (connector.enabled)
                TextButton(
                  onPressed: connector.disable,
                  child: const Text(
                    '关闭连接',
                    style: TextStyle(color: PasteColors.crimson),
                  ),
                ),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  } finally {
    connector.clearCode();
  }
}
