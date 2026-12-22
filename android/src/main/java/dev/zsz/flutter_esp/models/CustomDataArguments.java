package dev.zsz.flutter_esp.models;

import java.util.Map;

public class CustomDataArguments {
    public final String path;
    public final byte[] data;

    CustomDataArguments(String path, byte[] data) {
        this.path = path;
        this.data = data;
    }

    // Parse Object to CustomDataArguments
    public static CustomDataArguments fromMap(Object arguments) {
        Map<String, Object> map = (Map<String, Object>) arguments;
        String path = (String) map.get("path");
        byte[] data = (byte[]) map.get("data");
        if (path == null || path.isEmpty() || data == null) {
            throw new IllegalArgumentException("path and data are required");
        }
        return new CustomDataArguments(path, data);
    }
}
