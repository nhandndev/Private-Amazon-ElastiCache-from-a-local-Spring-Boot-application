package com.example.productlab;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.cache.annotation.EnableCaching;

@SpringBootApplication
@EnableCaching
public class ProductLabApplication {
    public static void main(String[] args) {
        SpringApplication.run(ProductLabApplication.class, args);
    }
}
