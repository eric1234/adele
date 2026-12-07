import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

// 3x PNG raster of the unmodified mark from the official continue-black format:
// https://developers.openai.com/assets/siwc/sign-in-buttons/chatgpt-logo-white.svg
// Source SHA-256: 568ce2e8701934856aaafc0ed1c3d0300f6c2ff384d0ae743dd1dea08570e12c
// Embed in the EVC: no asset lookup, network or filesystem permission at runtime.
final _mark = Uint8List.fromList(
  Base64Codec().decode(
    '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',
  ),
);

Widget continueWithChatGpt(void Function() onPressed) => ClipRRect(
  borderRadius: BorderRadius.circular(12),
  child: Container(
    width: 242,
    constraints: BoxConstraints(minHeight: 45),
    color: Colors.black,
    child: TextButton(
      onPressed: onPressed,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: <Widget>[
            Image.memory(_mark, width: 21, height: 21),
            SizedBox(width: 12),
            Expanded(
              flex: 1,
              child: Text(
                'Continue with ChatGPT',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);
