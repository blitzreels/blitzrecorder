#pragma once

int br_media_sha256(const char* path, unsigned char* bytes);
int br_model_matches_sha256(const char* path, const char* sha256);
