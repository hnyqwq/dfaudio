// whisper.cpp 桥接接口
#pragma once
#include <string>

bool whisperBridgeLoad(const std::string& modelPath);
bool whisperBridgeLoaded();
void whisperBridgeFree();
void whisperBridgeCancel();
int whisperBridgeProgress();
int whisperBridgeEncodeInfo();
std::string whisperBridgeTranscribe(const std::string& wavPath, const std::string& language);
