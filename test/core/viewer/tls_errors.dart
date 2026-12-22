import 'dart:io';

/// What `dart:io` throws when the certificate callback refuses a certificate.
const refusedCertificate = HandshakeException(
  'Handshake error in client',
  OSError('CERTIFICATE_VERIFY_FAILED: self signed certificate(handshake.cc:298)'),
);

/// What it throws when the other side goes away during the handshake.
const droppedHandshake = HandshakeException(
  'Connection terminated during handshake',
);
