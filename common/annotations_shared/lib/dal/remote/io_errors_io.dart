import 'dart:io';

bool isIoNetworkException(Object error) =>
    error is SocketException || error is HttpException;
