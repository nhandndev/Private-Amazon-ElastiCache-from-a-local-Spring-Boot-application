package com.example.productlab.service;

import java.util.ArrayList;
import java.util.List;
import java.util.stream.Collectors;

import com.example.productlab.dto.ProductRequest;
import com.example.productlab.dto.ProductResponse;
import com.example.productlab.entity.Product;
import com.example.productlab.repository.ProductRepository;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.cache.annotation.CacheEvict;
import org.springframework.cache.annotation.Cacheable;
import org.springframework.cache.annotation.Caching;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

@Service
public class ProductService {
    private static final Logger log = LoggerFactory.getLogger(ProductService.class);
    private static final String PRODUCT_LIST_KEY = "'all'";

    private final ProductRepository repository;

    public ProductService(ProductRepository repository) {
        this.repository = repository;
    }
    @CacheEvict(cacheNames = "productList", key = PRODUCT_LIST_KEY)
    public ProductResponse createProduct(ProductRequest request) {
        Product product = new Product(request.name(), request.price(), request.stock());
        return ProductResponse.from(repository.save(product));
    }
    @Cacheable(cacheNames = "productList", key = PRODUCT_LIST_KEY)
    public List<ProductResponse> getAllProducts() {
        log.info("DB_READ all products");
        return repository.findAll().stream()
                .map(product -> ProductResponse.from(product))
                .collect(Collectors.toCollection(() -> new ArrayList<>()));
    }
    @Cacheable(cacheNames = "products",key = "#p0")
    public ProductResponse getProductById(Long id) {
        log.info("DB_READ product id={}", id);
        return ProductResponse.from(findProduct(id));
    }

    @Caching(evict = {
            @CacheEvict(cacheNames = "products",key = "#p0" ),
            @CacheEvict(cacheNames = "productList", key = PRODUCT_LIST_KEY)
    })
    public ProductResponse updateProduct(Long id, ProductRequest request) {
        Product product = findProduct(id);
        product.update(request.name(), request.price(), request.stock());
        return ProductResponse.from(repository.save(product));
    }
    @Caching(evict = {
            @CacheEvict(cacheNames = "products",key = "#p0" ),
            @CacheEvict(cacheNames = "productList", key = PRODUCT_LIST_KEY)
    })
    public void deleteProduct(Long id) {
        repository.delete(findProduct(id));
    }

    private Product findProduct(Long id) {
        return repository.findById(id)
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "Product not found"));
    }
}
