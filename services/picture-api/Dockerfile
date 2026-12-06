FROM node:22-alpine
WORKDIR /app
COPY server.mjs fuzzy_search.mjs users_store.mjs storage_db.mjs ./
COPY public ./public
RUN chown -R node:node /app
USER node
EXPOSE 8088
CMD ["node", "server.mjs"]
