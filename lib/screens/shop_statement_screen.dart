import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cross_file/cross_file.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../widgets/bottom_nav.dart';
import '../widgets/top_toast.dart';

class ShopStatementScreen extends StatefulWidget {
  final String shopId;
  final String shopName;
  final String tenantId;

  const ShopStatementScreen({
    super.key,
    required this.shopId,
    required this.shopName,
    required this.tenantId,
  });

  @override
  State<ShopStatementScreen> createState() => _ShopStatementScreenState();
}

class _ShopStatementScreenState extends State<ShopStatementScreen> {
  List<Map<String, dynamic>> _latestEntries = [];
  List<int> _availableYears = [DateTime.now().year];

  CollectionReference<Map<String, dynamic>> get _orders =>
      FirebaseFirestore.instance
          .collection("tenants")
          .doc(widget.tenantId)
          .collection("orders");

  CollectionReference<Map<String, dynamic>> get _payments =>
      FirebaseFirestore.instance
          .collection("tenants")
          .doc(widget.tenantId)
          .collection("shops")
          .doc(widget.shopId)
          .collection("statement_payments");

  double _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? "") ?? 0;
  }

  DateTime? _date(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  String _formatDate(dynamic value) {
    final date = _date(value);
    if (date == null) return "";
    final day = date.day.toString().padLeft(2, "0");
    final month = date.month.toString().padLeft(2, "0");
    return "$day/$month/${date.year}";
  }

  void _toast(String message, {bool error = true}) {
    if (!mounted || FirebaseAuth.instance.currentUser == null) return;
    if (error) {
      TopToast.error(context, message);
    } else {
      TopToast.success(context, message);
    }
  }

  void _safePop(BuildContext dialogContext, [double? result]) {
    if (!dialogContext.mounted) return;

    FocusManager.instance.primaryFocus?.unfocus();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!dialogContext.mounted) return;
      final navigator = Navigator.of(dialogContext);
      if (navigator.canPop()) {
        navigator.pop(result);
      }
    });
  }

  Future<void> _addPayment() async {
    final controller = TextEditingController();

    try {
      final amount = await showDialog<double>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text("Add payment"),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: "Amount paid",
              prefixText: "€ ",
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => _safePop(dialogContext),
              child: const Text("Cancel"),
            ),
            ElevatedButton(
              onPressed: () {
                final parsed = double.tryParse(
                  controller.text.trim().replaceAll(",", "."),
                );
                if (parsed == null || !parsed.isFinite || parsed <= 0) {
                  return;
                }
                _safePop(dialogContext, parsed);
              },
              child: const Text("Add"),
            ),
          ],
        ),
      );

      if (amount == null || !mounted) return;

      try {
        await _payments.add({
          "amount": amount,
          "createdAt": FieldValue.serverTimestamp(),
          "createdBy": FirebaseAuth.instance.currentUser?.uid ?? "",
        });
        _toast("Payment added to the statement.", error: false);
      } catch (e) {
        _toast("Could not add payment: $e");
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _exportStatement() async {
    if (_availableYears.isEmpty) {
      _toast('There are no statement years to export.');
      return;
    }

    final initialYear = _availableYears.contains(DateTime.now().year)
        ? DateTime.now().year
        : _availableYears.first;
    int chosenYear = initialYear;

    final yearToExport = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Export statement'),
          content: DropdownButtonFormField<int>(
            value: chosenYear,
            decoration: const InputDecoration(
              labelText: 'Select year',
              prefixIcon: Icon(Icons.calendar_today),
              border: OutlineInputBorder(),
            ),
            items: _availableYears.map((year) => DropdownMenuItem<int>(
              value: year,
              child: Text(year.toString()),
            )).toList(),
            onChanged: (year) {
              if (year != null) setDialogState(() => chosenYear = year);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(chosenYear),
              child: const Text('Export PDF'),
            ),
          ],
        ),
      ),
    );
    if (yearToExport == null || !mounted) return;

    try {
      // Calculate the balance brought forward from all previous years.
      double openingBalance = 0;
      for (final entry in _latestEntries) {
        final date = entry['dateTime'] as DateTime;
        if (date.year >= yearToExport) continue;

        final amount = (entry['amount'] as num).toDouble();
        openingBalance += entry['isPaid'] == true ? -amount : amount;
      }

      // Keep the transaction table limited to the selected year.
      final entries = _latestEntries.where((entry) {
        final date = entry['dateTime'] as DateTime;
        return date.year == yearToExport;
      }).toList();

      double totalPaid = 0;
      double totalOwes = 0;
      for (final entry in entries) {
        final amount = (entry['amount'] as num).toDouble();
        if (entry['isPaid'] == true) {
          totalPaid += amount;
        } else {
          totalOwes += amount;
        }
      }

      final closingBalance = openingBalance + totalOwes - totalPaid;

      final regularFontData = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
      final boldFontData = await rootBundle.load('assets/fonts/NotoSans-Bold.ttf');
      final regularFont = pw.Font.ttf(regularFontData);
      final boldFont = pw.Font.ttf(boldFontData);

      final document = pw.Document();
      final navy = PdfColor.fromHex('#0B1E40');
      final lightGrey = PdfColor.fromHex('#E8EDF2');
      document.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(36),
          theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
          build: (context) => [
            pw.Container(
              padding: const pw.EdgeInsets.only(bottom: 14),
              decoration: pw.BoxDecoration(
                border: pw.Border(bottom: pw.BorderSide(color: navy, width: 2)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(widget.shopName, style: pw.TextStyle(font: boldFont, fontSize: 20, color: navy)),
                  pw.SizedBox(height: 4),
                  pw.Text('Statement - $yearToExport', style: pw.TextStyle(fontSize: 13, color: PdfColors.grey700)),
                  pw.SizedBox(height: 4),
                  pw.Text('Generated: ${_formatDate(DateTime.now())}', style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
                ],
              ),
            ),
            pw.SizedBox(height: 18),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: pw.BoxDecoration(
                color: lightGrey,
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Column(
                children: [
                  pw.Row(
                    children: [
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              'OPENING BALANCE',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 8,
                                color: PdfColors.grey700,
                              ),
                            ),
                            pw.SizedBox(height: 3),
                            pw.Text(
                              '€${openingBalance.toStringAsFixed(2)}',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 13,
                                color: navy,
                              ),
                            ),
                          ],
                        ),
                      ),
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              'ORDERS THIS YEAR',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 8,
                                color: PdfColors.grey700,
                              ),
                            ),
                            pw.SizedBox(height: 3),
                            pw.Text(
                              '€${totalOwes.toStringAsFixed(2)}',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 13,
                                color: navy,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  pw.SizedBox(height: 12),
                  pw.Row(
                    children: [
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              'PAYMENTS THIS YEAR',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 8,
                                color: PdfColors.grey700,
                              ),
                            ),
                            pw.SizedBox(height: 3),
                            pw.Text(
                              '€${totalPaid.toStringAsFixed(2)}',
                              style: pw.TextStyle(
                                font: boldFont,
                                fontSize: 13,
                                color: navy,
                              ),
                            ),
                          ],
                        ),
                      ),
                      pw.Expanded(
                        child: pw.Container(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          decoration: pw.BoxDecoration(
                            color: navy,
                            borderRadius: pw.BorderRadius.circular(5),
                          ),
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(
                                'CLOSING BALANCE',
                                style: pw.TextStyle(
                                  font: boldFont,
                                  fontSize: 8,
                                  color: PdfColors.white,
                                ),
                              ),
                              pw.SizedBox(height: 3),
                              pw.Text(
                                '€${closingBalance.toStringAsFixed(2)}',
                                style: pw.TextStyle(
                                  font: boldFont,
                                  fontSize: 15,
                                  color: PdfColors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 18),
            if (entries.isEmpty)
              pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 24), child: pw.Center(child: pw.Text('No statement entries yet.')))
            else
              pw.TableHelper.fromTextArray(
                headers: ['Date', 'Paid', 'Owes'],
                data: entries.map((entry) {
                  final amount = (entry['amount'] as num).toDouble().toStringAsFixed(2);
                  final isPaid = entry['isPaid'] as bool;
                  return [entry['date'] as String, isPaid ? '€$amount' : '', isPaid ? '' : '€$amount'];
                }).toList(),
                headerStyle: pw.TextStyle(font: boldFont, color: PdfColors.white, fontSize: 10),
                headerDecoration: pw.BoxDecoration(color: navy),
                cellStyle: const pw.TextStyle(fontSize: 9),
                cellPadding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                border: pw.TableBorder(bottom: pw.BorderSide(color: lightGrey)),
                columnWidths: {
                  0: const pw.FlexColumnWidth(4),
                  1: const pw.FlexColumnWidth(3),
                  2: const pw.FlexColumnWidth(3),
                },
                cellAlignments: {
                  0: pw.Alignment.centerLeft,
                  1: pw.Alignment.center,
                  2: pw.Alignment.centerRight,
                },
              ),
          ],
        ),
      );

      final directory = await getTemporaryDirectory();
      final safeShopName = widget.shopName.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final file = File('${directory.path}/${safeShopName}_statement_$yearToExport.pdf');
      await file.writeAsBytes(await document.save(), flush: true);
      // iOS requires a valid source rectangle for the share popover.
      final renderObject = context.findRenderObject();
      Rect sharePositionOrigin = const Rect.fromLTWH(0, 0, 1, 1);
      if (renderObject is RenderBox && renderObject.hasSize) {
        final screenRect =
        renderObject.localToGlobal(Offset.zero) & renderObject.size;
        if (screenRect.width > 0 &&
            screenRect.height > 0 &&
            screenRect.left >= 0 &&
            screenRect.top >= 0) {
          sharePositionOrigin = screenRect;
        }
      }

      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/pdf')],
        text: '${widget.shopName} statement - $yearToExport',
        sharePositionOrigin: sharePositionOrigin,
      );
    } catch (e) {
      _toast('Could not export statement PDF: $e');
    }
  }

  Widget _cell(
      String value, {
        required int flex,
        bool bold = false,
        TextAlign align = TextAlign.left,
      }) {
    return Expanded(
      flex: flex,
      child: Text(
        value,
        textAlign: align,
        style: TextStyle(
          fontSize: 15,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shopOrdersQuery = _orders.where("shopId", isEqualTo: widget.shopId);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          "${widget.shopName} - Statement",
          style: const TextStyle(color: Colors.white),
        ),
        backgroundColor: const Color(0xff0B1E40),
        actions: [
          IconButton(
            tooltip: "Export statement PDF",
            onPressed: _exportStatement,
            icon: const Icon(Icons.picture_as_pdf, color: Colors.white),
          ),
          IconButton(
            tooltip: "Add payment",
            onPressed: _addPayment,
            icon: const Icon(
              Icons.add_circle,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: const BottomNav(
        currentIndex: 2,
        hasFab: false,
        isRootScreen: false,
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: shopOrdersQuery.snapshots(),
        builder: (context, orderSnap) {
          if (orderSnap.hasError) {
            return const Center(
              child: Text("Failed to load shop orders for statement."),
            );
          }
          if (!orderSnap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final statementOrders = orderSnap.data!.docs.where((doc) {
            final data = doc.data();
            return data["isExported"] == true &&
                data["wholesaleTotal"] != null;
          }).toList()
            ..sort((a, b) {
              final aDate = _date(a.data()["createdAt"]) ??
                  DateTime.fromMillisecondsSinceEpoch(0);
              final bDate = _date(b.data()["createdAt"]) ??
                  DateTime.fromMillisecondsSinceEpoch(0);
              return bDate.compareTo(aDate);
            });

          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _payments.orderBy("createdAt", descending: true).snapshots(),
            builder: (context, paymentSnap) {
              if (paymentSnap.hasError) {
                return const Center(
                  child: Text("Failed to load statement payments."),
                );
              }
              if (!paymentSnap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final paymentDocs = paymentSnap.data!.docs;
              final availableYears = <int>{DateTime.now().year};
              for (final doc in statementOrders) {
                final date = _date(doc.data()["createdAt"]);
                if (date != null) availableYears.add(date.year);
              }
              for (final doc in paymentDocs) {
                final date = _date(doc.data()["createdAt"]);
                if (date != null) availableYears.add(date.year);
              }
              _availableYears = availableYears.toList()
                ..sort((a, b) => b.compareTo(a));

              double totalOwes = 0;
              double totalPaid = 0;
              final entries = <Map<String, dynamic>>[];

              for (final doc in statementOrders) {
                final data = doc.data();
                final date = _date(data["createdAt"]);
                if (date == null) continue;
                final amount = _toDouble(data["wholesaleTotal"]);
                totalOwes += amount;
                entries.add({
                  "dateTime": date,
                  "date": _formatDate(data["createdAt"]),
                  "isPaid": false,
                  "amount": amount,
                });
              }

              for (final doc in paymentDocs) {
                final data = doc.data();
                final date = _date(data["createdAt"]);
                if (date == null) continue;
                final amount = _toDouble(data["amount"]);
                totalPaid += amount;
                entries.add({
                  "dateTime": date,
                  "date": _formatDate(data["createdAt"]),
                  "isPaid": true,
                  "amount": amount,
                });
              }

              entries.sort(
                    (a, b) => (b["dateTime"] as DateTime)
                    .compareTo(a["dateTime"] as DateTime),
              );

              final balance = totalOwes - totalPaid;
              _latestEntries = List<Map<String, dynamic>>.from(entries);

              return ListView(
                padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
                children: [
                  Row(
                    children: [
                      _cell("Balance", flex: 4, bold: true),
                      _cell(
                        "€${totalPaid.toStringAsFixed(2)}",
                        flex: 3,
                        bold: true,
                        align: TextAlign.center,
                      ),
                      Expanded(
                        flex: 3,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xff0B1E40),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              "€${balance.toStringAsFixed(2)}",
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _cell("Date", flex: 4, bold: true),
                      _cell("Paid", flex: 3, bold: true, align: TextAlign.center),
                      _cell("Owes", flex: 3, bold: true, align: TextAlign.right),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: Colors.blueGrey.shade300,
                  ),
                  if (entries.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(child: Text("No statement entries yet.")),
                    )
                  else
                    ...entries.map((entry) {
                      final amount =
                      (entry["amount"] as double).toStringAsFixed(2);
                      final isPaid = entry["isPaid"] as bool;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                _cell(entry["date"] as String, flex: 4),
                                _cell(
                                  isPaid ? "€$amount" : "",
                                  flex: 3,
                                  align: TextAlign.center,
                                ),
                                _cell(
                                  isPaid ? "" : "€$amount",
                                  flex: 3,
                                  align: TextAlign.right,
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Divider(
                              height: 1,
                              color: Colors.blueGrey.shade100,
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              );
            },
          );
        },
      ),
    );
  }
}